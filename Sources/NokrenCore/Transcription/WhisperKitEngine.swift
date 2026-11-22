import Foundation
import WhisperKit

/// WhisperKit backend for transcription: Core ML on-device, models from `TranscriptionModel`'s store.
public struct WhisperKitEngine: TranscriptionEngine {
    public init() {}

    /// Under a sandbox without IOSurface, Core ML can't run and WhisperKit's AVAudioFile reader raises an
    /// Objective-C exception on compressed audio, which kills the process. Refuse before either is reached.
    public func checkAvailability() throws {
        guard SandboxProbe.canCreateIOSurface else { throw TranscriptionError.computeUnavailable }
    }

    public func transcribe(audioFile: URL, options: TranscriptionOptions,
                           progress: @escaping @Sendable (JobProgress) -> Void) async throws -> (segments: [TranscriptionSegment], language: String?) {
        try checkAvailability()
        // The name comes from saved settings or history; only catalog names may become a model path.
        guard TranscriptionModel.catalog.contains(where: { $0.name == options.model }),
              TranscriptionModel.isDownloaded(options.model) else {
            throw TranscriptionError.modelMissing(options.model)
        }
        return try await WhisperKitStore.shared.transcribe(
            model: options.model,
            audioFile: audioFile,
            language: options.language.whisperCode,
            progress: progress
        )
    }
}

/// Owns the loaded WhisperKit instance. One transcription runs at a time (a WhisperKit instance must
/// not decode two files at once, and two loaded models would double memory). Only one model stays
/// loaded; it is unloaded after `idleUnload` without work so an idle app doesn't hold hundreds of MB.
actor WhisperKitStore {
    static let shared = WhisperKitStore()
    private static let idleUnload: Duration = .seconds(120)

    private var loaded: (model: String, kit: WhisperKit)?
    private var busy = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []
    private var idleUnloadTask: Task<Void, Never>?

    func transcribe(model: String, audioFile: URL, language: String?,
                    progress: @escaping @Sendable (JobProgress) -> Void) async throws -> (segments: [TranscriptionSegment], language: String?) {
        try await acquire(progress: progress)
        defer { release() }
        do {
            try Task.checkCancellation()
            let engine = try await engine(named: model, progress: progress)
            // Loading has no cancellation points; a large model can take a while to load cold.
            try Task.checkCancellation()
            return try await run(engine: engine, audioFile: audioFile, language: language, progress: progress)
        } catch let error as TranscriptionError {
            throw error
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw TranscriptionError.engineFailed(audioFile.lastPathComponent, log: [error.localizedDescription])
        }
    }

    /// Takes the slot or queues for it. A job cancelled while queued leaves the queue at once instead
    /// of waiting for the running transcription; it never holds the slot, so it must not release it.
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

    /// Hands the slot straight to the next waiter (busy stays true) or frees it and arms the idle unload.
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

    private func engine(named model: String, progress: @escaping @Sendable (JobProgress) -> Void) async throws -> WhisperKit {
        if let loaded, loaded.model == model { return loaded.kit }
        if let previous = loaded {
            loaded = nil
            await previous.kit.unloadModels()
        }
        progress(JobProgress(phase: "Loading Model"))
        let folder = TranscriptionModel.folder(for: model)
        // download: false and a local tokenizer: loading never touches the network.
        let config = WhisperKitConfig(model: model, modelFolder: folder.path, tokenizerFolder: folder, download: false)
        let engine = try await WhisperKit(config)
        loaded = (model, engine)
        return engine
    }

    private func run(engine: WhisperKit, audioFile: URL, language: String?,
                     progress: @escaping @Sendable (JobProgress) -> Void) async throws -> (segments: [TranscriptionSegment], language: String?) {
        // WhisperKit's own Progress counts finished VAD chunks plus seek position inside running ones,
        // so it's real work done. The max of segment end times isn't: parallel workers decode chunks
        // from all over the file. Capped below 1 until the run returns; never moves backwards.
        let overall = engine.progress
        let highest = Highest()
        engine.segmentDiscoveryCallback = { _ in
            let fraction = highest.update(min(0.95, overall.fractionCompleted))
            progress(JobProgress(fraction: fraction, phase: "Transcribing"))
        }
        defer { engine.segmentDiscoveryCallback = nil }
        let flag = CancelFlag()
        // Sequential long-form decoding silently dropped whole windows of speech (77 s in one 22-min
        // episode); VAD chunking keeps them. 4 workers instead of the macOS default 16: ~20% slower,
        // ~130 MB less peak memory with `small`.
        var options = DecodingOptions(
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
        let results = try await withTaskCancellationHandler {
            let outcome = try await engine.transcribe(
                audioPath: audioFile.path,
                decodeOptions: options
            ) { _ in
                // Returning false stops decoding: that's how cancellation reaches WhisperKit's loop.
                if Task.isCancelled || flag.isCancelled {
                    return false
                }
                return true
            }
            try Task.checkCancellation()
            return outcome
        } onCancel: {
            flag.cancel()
        }

        let segments = results.flatMap(\.segments)
            .sorted { $0.start < $1.start }
            .map { TranscriptionSegment(start: Double($0.start), end: Double($0.end), text: Self.visibleText($0.text)) }
            .filter { !$0.text.isEmpty }
        guard !segments.isEmpty else { throw TranscriptionError.noSpeech(audioFile.lastPathComponent) }
        return (segments, results.first?.language)
    }

    /// `skipSpecialTokens` covers decoding, but timestamp/control tokens (`<|0.00|>`, `<|en|>`) have
    /// leaked into segment text in some WhisperKit paths; strip any that remain. `[BLANK_AUDIO]` is
    /// Whisper's marker for a window without speech, not content. Russian Whisper learned subtitle
    /// credits from its training data and emits them over music and effects ("Корректор А.Егорова");
    /// a segment that is nothing but such credits is dropped.
    static func visibleText(_ text: String) -> String {
        let visible = text.replacing(/<\|[^|]*\|>/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let credits = /(?:(?:Редактор субтитров|Корректор)\s+\p{Lu}\.\s?\p{Lu}[\p{L}-]+\.?\s*)+/
        if visible == "[BLANK_AUDIO]" || visible.wholeMatch(of: credits) != nil { return "" }
        return visible
    }
}

/// Cancellation signal that survives into WhisperKit's @Sendable decode callback.
private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

/// Highest value seen so far, shared with the segment callback.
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
