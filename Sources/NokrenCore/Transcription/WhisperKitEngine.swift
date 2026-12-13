import AVFoundation
import Foundation
import SpeakerKit
import WhisperKit

public struct WhisperKitEngine: TranscriptionEngine {
    public init() {}

    /// Why transcription can't run in this process, checked before any model or source handling. Without IOSurface,
    /// Core ML can't run and WhisperKit's AVAudioFile reader raises an uncatchable Objective-C exception.
    public static var unavailable: TranscriptionError? {
        #if arch(x86_64)
        // WhisperKit 1.1.1 fills its Float16 Core ML inputs with 4-byte Floats on Intel and writes past them (SIGSEGV).
        .needsAppleSilicon
        #else
        SandboxProbe.canCreateIOSurface ? nil : .computeUnavailable
        #endif
    }

    public func checkAvailability() throws {
        if let error = Self.unavailable { throw error }
    }

    public func transcribe(audioFile: URL, options: TranscriptionOptions,
                           progress: @escaping @Sendable (JobProgress) -> Void) async throws -> SpeechTranscript {
        try checkAvailability()
        // Read once: the folder setting can change while this job runs.
        let store = TranscriptionModel.modelsDirectory
        // The name comes from saved settings, history or an agent; only an installed model's folder name may become a path.
        guard TranscriptionModel.isValidName(options.model), TranscriptionModel.isDownloaded(options.model, store: store) else {
            throw TranscriptionError.modelMissing(options.model)
        }
        let multilingual = TranscriptionModel.isMultilingual(options.model, store: store)
        let language = options.language == TranscriptionLanguages.automatic ? nil : options.language
        if let language, !TranscriptionLanguages.supported(multilingual: multilingual).contains(language) {
            throw TranscriptionError.languageUnsupported(language, model: options.model)
        }
        if options.identifiesSpeakers {
            if let count = options.speakerCount, !(1...SpeakerModel.maxSpeakerCount).contains(count) {
                throw TranscriptionError.speakerCountInvalid(count)
            }
            guard SpeakerModel.isDownloaded(store: store) else { throw TranscriptionError.speakerModelMissing }
        }
        return try await WhisperKitStore.shared.transcribe(
            model: options.model,
            folder: TranscriptionModel.folder(for: options.model, store: store),
            speakerFolder: SpeakerModel.folder(store: store),
            audioFile: audioFile,
            // An English-only model has no language tokens to detect with.
            language: multilingual ? language : "en",
            options: options,
            progress: progress
        )
    }
}

/// One transcription at a time (an instance can't decode two files at once) and one loaded model, unloaded after
/// `idleUnload`. Speaker identification runs in the same slot, after the transcription, so the two never compete for
/// the Neural Engine and memory.
actor WhisperKitStore {
    static let shared = WhisperKitStore()
    private static let idleUnload: Duration = .seconds(120)

    private var loaded: (model: String, kit: WhisperKit)?
    private var speakerKit: (folder: String, kit: SpeakerKit)?
    private var busy = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []
    private var idleUnloadTask: Task<Void, Never>?

    func transcribe(model: String, folder: URL, speakerFolder: URL, audioFile: URL, language: String?, options: TranscriptionOptions,
                    progress: @escaping @Sendable (JobProgress) -> Void) async throws -> SpeechTranscript {
        try await acquire(progress: progress)
        defer { release() }
        do {
            try Task.checkCancellation()
            let engine = try await engine(named: model, folder: folder, progress: progress)
            // Loading has no cancellation points; a large model can take a while to load cold.
            try Task.checkCancellation()
            return try await run(engine: engine, audioFile: audioFile, speakerFolder: speakerFolder, language: language, options: options, progress: progress)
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

    /// Both are cleared before the first suspension: a job that acquires the slot during an unload must not find a
    /// kit that is being unloaded.
    private func unloadIfIdle() async {
        guard !busy else { return }
        let current = loaded
        let speakers = speakerKit
        loaded = nil
        speakerKit = nil
        await current?.kit.unloadModels()
        await speakers?.kit.unloadModels()
    }

    /// Path plus inode: a model deleted and installed again under the same name (or replaced by a re-download) is a
    /// new folder, so a cached kit with the old weights is never reused.
    static func identity(of folder: URL) -> String? {
        var info = stat()
        guard stat(folder.path, &info) == 0 else { return nil }
        return "\(folder.path)#\(info.st_dev):\(info.st_ino)"
    }

    private func speakers(folder: URL, progress: @Sendable (JobProgress) -> Void) async throws -> SpeakerKit {
        guard let identity = Self.identity(of: folder) else { throw TranscriptionError.speakerModelMissing }
        if let speakerKit, speakerKit.folder == identity { return speakerKit.kit }
        if let previous = speakerKit {
            speakerKit = nil
            await previous.kit.unloadModels()
        }
        progress(JobProgress(phase: "Loading Model"))
        // download: false and a local folder: loading never touches the network.
        let kit = try await SpeakerKit(PyannoteConfig(modelFolder: folder.path, download: false, load: true, verbose: false, logLevel: .none))
        speakerKit = (identity, kit)
        return kit
    }

    /// Who speaks when. Overlapping speech comes back as one turn per speaker.
    private func diarize(_ audio: [Float], folder: URL, count: Int?, progress: @escaping @Sendable (JobProgress) -> Void) async throws -> [SpeakerTurn] {
        let kit = try await speakers(folder: folder, progress: progress)
        try Task.checkCancellation()
        progress(JobProgress(fraction: 0, phase: "Identifying Speakers"))
        let highest = Highest()
        let result = try await kit.diarize(audioArray: audio, options: PyannoteDiarizationOptions(numberOfSpeakers: count)) { done in
            progress(JobProgress(fraction: highest.update(min(0.99, done.fractionCompleted)), phase: "Identifying Speakers"))
        }
        try Task.checkCancellation()
        return result.segments.flatMap { segment in
            segment.speaker.speakerIds.map { SpeakerTurn(speaker: $0, start: Double(segment.startTime), end: Double(segment.endTime)) }
        }
    }

    private func engine(named model: String, folder: URL, progress: @escaping @Sendable (JobProgress) -> Void) async throws -> WhisperKit {
        // Checked again here: the job may have waited for the slot while the model was deleted (app, CLI or agent).
        guard let identity = Self.identity(of: folder), TranscriptionModel.isDownloaded(model, store: folder.deletingLastPathComponent()) else {
            throw TranscriptionError.modelMissing(model)
        }
        if let loaded, loaded.model == identity { return loaded.kit }
        if let previous = loaded {
            loaded = nil
            await previous.kit.unloadModels()
        }
        progress(JobProgress(phase: "Loading Model"))
        // download: false and a local tokenizer: loading never touches the network.
        let config = WhisperKitConfig(model: folder.lastPathComponent, modelFolder: folder.path, tokenizerFolder: folder, textDecoder: FallbackSamplingDecoder(), download: false)
        let engine = try await WhisperKit(config)
        loaded = (identity, engine)
        return engine
    }

    private func run(engine: WhisperKit, audioFile: URL, speakerFolder: URL, language: String?, options transcription: TranscriptionOptions,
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
        // WhisperKit 1.1.1 prefills every window with <|0.00|> (its TimestampRulesFilter has a TODO to let the
        // model pick the first timestamp), so a window that opens on silence gets timestamp tokens anchored at
        // 0: pyannote's sample.wav came back as 0-1 s, 1-2 s, 2-3 s cues for speech that starts at 6.7 s. Word
        // alignment re-derives segment bounds from cross-attention; the decoder computes the alignment weights
        // anyway. Speaker labels need each word's time too.
        options.wordTimestamps = true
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

        let lines = results.flatMap { result in
            result.segments.map { segment in
                SpeakerAlignment.Line(start: Double(segment.start), end: Double(segment.end), text: Self.visibleText(segment.text), language: result.language,
                                      words: (segment.words ?? []).map { .init(start: Double($0.start), end: Double($0.end), text: $0.word) })
            }
        }
            .sorted { $0.start < $1.start }
            .filter { !$0.text.isEmpty }
        guard !lines.isEmpty else { throw TranscriptionError.noSpeech(audioFile.lastPathComponent) }
        var segments = lines.map { TranscriptionSegment(start: $0.start, end: $0.end, text: $0.text, language: $0.language) }
        var speakers: Int?
        if transcription.identifiesSpeakers {
            let audio = try padded ?? AudioProcessor.loadAudioAsFloatArray(fromPath: audioFile.path)
            let turns = try await diarize(audio, folder: speakerFolder, count: transcription.speakerCount, progress: progress)
            segments = SpeakerAlignment.label(lines, turns: turns)
            speakers = Set(segments.compactMap(\.speaker)).count
        }
        var speech: [String: Double] = [:]
        for segment in segments { if let code = segment.language { speech[code, default: 0] += segment.end - segment.start } }
        let main = language ?? speech.max { $0.value < $1.value }?.key
        return SpeechTranscript(segments: segments, language: main, languageConfidence: language == nil ? confidence : nil, speakers: speakers)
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
