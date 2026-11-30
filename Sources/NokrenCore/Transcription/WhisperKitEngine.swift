import AVFoundation
import Foundation
import WhisperKit

public struct WhisperKitEngine: TranscriptionEngine {
    public init() {}

    /// Without IOSurface, Core ML can't run and WhisperKit's AVAudioFile reader raises an uncatchable Objective-C
    /// exception; refuse first.
    public func checkAvailability() throws {
        guard SandboxProbe.canCreateIOSurface else { throw TranscriptionError.computeUnavailable }
    }

    public func transcribe(audioFile: URL, options: TranscriptionOptions,
                           progress: @escaping @Sendable (JobProgress) -> Void) async throws -> SpeechTranscript {
        try checkAvailability()
        // The name comes from saved settings, history or an agent; only an installed model's folder name may become a path.
        guard TranscriptionModel.isValidName(options.model), TranscriptionModel.isDownloaded(options.model) else {
            throw TranscriptionError.modelMissing(options.model)
        }
        let multilingual = TranscriptionModel.isMultilingual(options.model)
        let language = options.language == TranscriptionLanguages.automatic ? nil : options.language
        if let language, !TranscriptionLanguages.supported(multilingual: multilingual).contains(language) {
            throw TranscriptionError.languageUnsupported(language, model: options.model)
        }
        return try await WhisperKitStore.shared.transcribe(
            model: options.model,
            folder: TranscriptionModel.folder(for: options.model),
            audioFile: audioFile,
            // An English-only model has no language tokens to detect with.
            language: multilingual ? language : "en",
            options: options,
            progress: progress
        )
    }
}

/// One transcription at a time (an instance can't decode two files at once) and one loaded model, unloaded after
/// `idleUnload`.
actor WhisperKitStore {
    static let shared = WhisperKitStore()
    private static let idleUnload: Duration = .seconds(120)

    private var loaded: (model: String, kit: WhisperKit)?
    private var busy = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []
    private var idleUnloadTask: Task<Void, Never>?

    func transcribe(model: String, folder: URL, audioFile: URL, language: String?, options: TranscriptionOptions,
                    progress: @escaping @Sendable (JobProgress) -> Void) async throws -> SpeechTranscript {
        try await acquire(progress: progress)
        defer { release() }
        do {
            try Task.checkCancellation()
            let engine = try await engine(named: model, folder: folder, progress: progress)
            // Loading has no cancellation points; a large model can take a while to load cold.
            try Task.checkCancellation()
            return try await run(engine: engine, audioFile: audioFile, language: language, options: options, progress: progress)
        } catch let error as TranscriptionError {
            throw error
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw TranscriptionError.engineFailed(audioFile.lastPathComponent, log: [error.localizedDescription])
        }
    }

    /// A job cancelled while queued never holds the slot, so it must not release it.
    private func acquire(progress: @Sendable (JobProgress) -> Void) async throws {
        idleUnloadTask?.cancel()
        guard busy else {
            busy = true
            return
        }
        progress(JobProgress(phase: "Waiting"))
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append((id: id, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.dropWaiter(id) }
        }
    }

    private func dropWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
            idleUnloadTask = Task {
                try? await Task.sleep(for: Self.idleUnload)
                guard !Task.isCancelled else { return }
                await self.unloadIfIdle()
            }
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    private func unloadIfIdle() async {
        guard !busy, let current = loaded else { return }
        loaded = nil
        await current.kit.unloadModels()
    }

    private func engine(named model: String, folder: URL, progress: @escaping @Sendable (JobProgress) -> Void) async throws -> WhisperKit {
        // Keyed by path: the same name in a different store (Settings › Transcription › folder) is a different model.
        let model = folder.path
        if let loaded, loaded.model == model { return loaded.kit }
        if let previous = loaded {
            loaded = nil
            await previous.kit.unloadModels()
        }
        progress(JobProgress(phase: "Loading Model"))
        // download: false and a local tokenizer: loading never touches the network.
        let config = WhisperKitConfig(model: folder.lastPathComponent, modelFolder: folder.path, tokenizerFolder: folder, download: false)
        let engine = try await WhisperKit(config)
        loaded = (model, engine)
        return engine
    }

    private func run(engine: WhisperKit, audioFile: URL, language: String?, options transcription: TranscriptionOptions,
                     progress: @escaping @Sendable (JobProgress) -> Void) async throws -> SpeechTranscript {
        // The detection decoding uses per chunk has no probability; this pass over the first 30 s has one.
        var confidence: Double?
        if language == nil, let detected = try? await engine.detectLanguage(audioPath: audioFile.path), let logProbability = detected.langProbs[detected.language] {
            confidence = Double(exp(logProbability))
        }
        // WhisperKit's Progress counts real work; the max segment end time doesn't (parallel workers decode all
        // over the file). Capped below 1, never moves backwards.
        let overall = engine.progress
        let highest = Highest()
        engine.segmentDiscoveryCallback = { _ in
            let fraction = highest.update(min(0.95, overall.fractionCompleted))
            progress(JobProgress(fraction: fraction, phase: "Transcribing"))
        }
        defer { engine.segmentDiscoveryCallback = nil }
        let flag = CancelFlag()
        let duration = Self.duration(of: audioFile)
        // Sequential long-form decoding silently dropped whole windows of speech (77 s in one 22-min
        // episode); VAD chunking keeps them. 4 workers instead of the macOS default 16: ~20% slower,
        // ~130 MB less peak memory with `small`.
        var options = DecodingOptions(
            task: transcription.translatesToEnglish ? .translate : .transcribe,
            language: language,
            temperature: 0,
            detectLanguage: language == nil,
            skipSpecialTokens: true,
            concurrentWorkerCount: 4,
            chunkingStrategy: .vad
        )
        // WhisperKit-only check (not in OpenAI Whisper): a VAD chunk that starts mid-sentence has an
        // unlikely first token, the fallback climbs to temperature 1.0 and samples <|endoftext|>, and the
        // whole ~30 s chunk comes back empty (51 s of speech lost in one 14-min lecture). The no-speech,
        // log-prob and compression-ratio checks still apply.
        options.firstTokenLogProbThreshold = nil
        let vocabulary = transcription.vocabulary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !vocabulary.isEmpty, let tokenizer = engine.tokenizer {
            // Whisper's prompt is the text "before" the window; a leading space matches how words follow each other.
            options.promptTokens = tokenizer.encode(text: " " + vocabulary).filter { $0 < tokenizer.specialTokens.specialTokenBegin }
            options.usePrefillPrompt = true
        }
        // A clip under 2 s ("Hello.", 0.7 s) came back as no speech; padded with silence it reads correctly.
        let padded = duration < 2 ? try AudioProcessor.loadAudioAsFloatArray(fromPath: audioFile.path) + [Float](repeating: 0, count: 32_000) : nil
        let results = try await withTaskCancellationHandler {
            let keepGoing: TranscriptionCallback = { _ in
                // Returning false stops decoding: that's how cancellation reaches WhisperKit's loop.
                if Task.isCancelled || flag.isCancelled {
                    return false
                }
                return true
            }
            let outcome = if let padded {
                try await engine.transcribe(audioArray: padded, decodeOptions: options, callback: keepGoing)
            } else {
                try await engine.transcribe(audioPath: audioFile.path, decodeOptions: options, callback: keepGoing)
            }
            try Task.checkCancellation()
            return outcome
        } onCancel: {
            flag.cancel()
        }

        let segments = results.flatMap { result in
            result.segments.map { TranscriptionSegment(start: Double($0.start), end: Double($0.end), text: Self.visibleText($0.text), language: result.language) }
        }
            .sorted { $0.start < $1.start }
            .filter { !$0.text.isEmpty }
        guard !segments.isEmpty else { throw TranscriptionError.noSpeech(audioFile.lastPathComponent) }
        var speech: [String: Double] = [:]
        for segment in segments { if let code = segment.language { speech[code, default: 0] += segment.end - segment.start } }
        let main = language ?? speech.max { $0.value < $1.value }?.key
        return SpeechTranscript(segments: segments, language: main, languageConfidence: language == nil ? confidence : nil)
    }

    static func duration(of file: URL) -> Double {
        guard let audio = try? AVAudioFile(forReading: file) else { return .infinity }
        return Double(audio.length) / audio.fileFormat.sampleRate
    }

    /// Control tokens leak into segment text in some WhisperKit paths. Russian Whisper emits subtitle credits
    /// ("Корректор А.Егорова") over music; a segment of only such credits is dropped.
    static func visibleText(_ text: String) -> String {
        let visible = text.replacing(/<\|[^|]*\|>/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let credits = /(?:(?:Редактор субтитров|Корректор)\s+\p{Lu}\.\s?\p{Lu}[\p{L}-]+\.?\s*)+/
        if visible == "[BLANK_AUDIO]" || visible.wholeMatch(of: credits) != nil { return "" }
        return visible
    }
}

private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

private final class Highest: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Double = 0

    func update(_ candidate: Double) -> Double {
        lock.withLock {
            value = max(value, candidate)
            return value
        }
    }
}
