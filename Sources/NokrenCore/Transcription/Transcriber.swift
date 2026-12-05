import AVFoundation
import Foundation

public struct Transcriber: Sendable {
    public var toolchain: Toolchain
    public var engine: any TranscriptionEngine
    /// nil: the app's saved policy and folder, read when the job starts.
    public var modelSettings: TranscriptionModelSettings?

    public init(toolchain: Toolchain, engine: (any TranscriptionEngine)? = nil, modelSettings: TranscriptionModelSettings? = nil) {
        self.toolchain = toolchain
        self.engine = engine ?? WhisperKitEngine()
        self.modelSettings = modelSettings
    }

    public func run(_ request: TranscriptionRequest, progress: @escaping @Sendable (JobProgress) -> Void) async throws -> JobOutcome {
        var options = request.options
        var notes: [String] = []

        try engine.checkAvailability()
        let models = modelSettings ?? .current
        let store = models.folder ?? TranscriptionModel.defaultDirectory
        if options.model == TranscriptionModel.automatic {
            if let choice = TranscriptionModel.automaticChoice(language: options.language, store: store) {
                options.model = choice
            } else if models.policy == .automatic {
                options.model = TranscriptionModel.defaultName
            } else {
                throw TranscriptionError.modelMissing(TranscriptionModel.automatic)
            }
            notes.append(String(localized: "Model: \(TranscriptionModel.catalog.first { $0.name == options.model }?.displayName ?? options.model)."))
        }
        if models.policy == .automatic, !TranscriptionModel.isDownloaded(options.model, store: store),
           TranscriptionModel.catalog.contains(where: { $0.name == options.model }) {
            progress(JobProgress(phase: "Downloading Model"))
            try await TranscriptionModel.download(options.model, store: store, policy: models.policy) { fraction in
                progress(JobProgress(fraction: fraction, phase: "Downloading Model"))
            }
            notes.append(String(localized: "The model was downloaded first (Settings › Transcription › Model Downloads: Automatic)."))
        }
        if options.identifiesSpeakers, !SpeakerModel.isDownloaded(store: store) {
            guard models.policy == .automatic else { throw TranscriptionError.speakerModelMissing }
            progress(JobProgress(phase: "Downloading Model"))
            try await SpeakerModel.download(store: store, policy: models.policy) { fraction in
                progress(JobProgress(fraction: fraction, phase: "Downloading Model"))
            }
            notes.append(String(localized: "The speaker identification model was downloaded first (Settings › Transcription › Model Downloads: Automatic)."))
        }
        let prepared = try await extractAudioIfVideo(request.source, progress: progress)
        notes.append(contentsOf: prepared.notes)
        defer {
            if prepared.audioFile != request.source {
                try? FileManager.default.removeItem(at: prepared.audioFile.deletingLastPathComponent())
            }
        }

        let result = try await engine.transcribe(audioFile: prepared.audioFile, options: options, progress: progress)
        let multilingual = TranscriptionModel.isMultilingual(options.model, store: store)
        if !multilingual, options.language == TranscriptionLanguages.automatic {
            notes.append(String(localized: "This model knows only English; speech in another language comes out as made-up English text."))
        } else if options.language == TranscriptionLanguages.automatic, let detected = result.language {
            let confidence = result.languageConfidence.map { String(localized: " (\(Int(($0 * 100).rounded()))% sure in the first 30 s)") } ?? ""
            notes.append(String(localized: "Detected language: \(TranscriptionLanguages.name(of: detected)) (\(detected))\(confidence)."))
            let others = Set(result.segments.compactMap(\.language)).subtracting([detected])
            if !others.isEmpty {
                notes.append(String(localized: "Parts were decoded as \(others.sorted().joined(separator: ", ")); per-chunk language detection is approximate."))
            }
        }

        if let speakers = result.speakers {
            notes.append(speakers == 0 ? String(localized: "No voices could be told apart; the transcript has no speaker labels.")
                                       : String(localized: "Speakers identified: \(speakers)."))
        }

        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: request.destinationDirectory, withIntermediateDirectories: true)
        let baseName = request.source.deletingPathExtension().lastPathComponent
        var outputs: [URL] = []
        do {
            for format in TranscriptionExport.allCases where options.exports.contains(format) {
                try Task.checkCancellation()
                let contents: String
                switch format {
                case .txt: contents = TranscriptionExporter.text(result.segments, speakerNames: options.speakerNames)
                case .json: contents = TranscriptionExporter.json(result, model: options.model, speakerNames: options.speakerNames)
                case .srt, .vtt: contents = TranscriptionExporter.subtitles(result.segments, format: format, speakerNames: options.speakerNames)
                }
                let temporary = OutputFile.temporaryURL(in: request.destinationDirectory, fileExtension: format.rawValue)
                defer { try? FileManager.default.removeItem(at: temporary) }
                do {
                    try Data(contents.utf8).write(to: temporary, options: .atomic)
                    outputs.append(try OutputFile.commit(temporary, directory: request.destinationDirectory, baseName: baseName, fileExtension: format.rawValue))
                } catch {
                    throw ImageConversionError.destinationUnavailable(request.destinationDirectory.path)
                }
            }
        } catch {
            // All formats or none: a cancelled or failed job leaves nothing half-exported.
            for output in outputs { try? FileManager.default.removeItem(at: output) }
            throw error
        }
        // No inputBytes: a transcript isn't a smaller copy of its source, so "48 MB → 12 KB" and a saving would mislead.
        return JobOutcome(outputs: outputs, outputBytes: outputs.compactMap(OutputFile.size(of:)).reduce(0, +), notes: notes,
                          language: result.language, languageConfidence: result.languageConfidence, speakers: result.speakers)
    }

    private struct Prepared: Sendable {
        var audioFile: URL
        var notes: [String]
    }

    /// Audio in containers AVAudioFile can't open (audio-only WebM, Matroska) is extracted like video.
    private func extractAudioIfVideo(_ source: URL, progress: @escaping @Sendable (JobProgress) -> Void) async throws -> Prepared {
        guard let ffmpeg = toolchain.ffmpeg else {
            // A Mac without Homebrew: AVAudioFile reads the common audio files and the audio of MP4 and MOV movies.
            guard (try? AVAudioFile(forReading: source)) != nil else { throw MediaConversionError.ffmpegMissing }
            return Prepared(audioFile: source, notes: [])
        }
        let ffprobe = toolchain.ffprobe ?? MediaConverter.ffprobeNextTo(ffmpeg)
        // Anything ffprobe can't read, or that has no audio, never reaches the model.
        guard let probe = try? await MediaConverter.probe(source, ffprobe: ffprobe) else {
            throw MediaConversionError.unreadable(source.lastPathComponent)
        }
        guard probe.audio != nil else { throw MediaConversionError.noAudioStream(source.lastPathComponent) }
        let isVideo = probe.video != nil
        guard isVideo || (try? AVAudioFile(forReading: source)) == nil else { return Prepared(audioFile: source, notes: []) }
        progress(JobProgress(phase: isVideo ? "Extracting Audio" : "Converting Audio"))
        var options = MediaConversionOptions()
        options.purpose = .extractAudio
        options.audioFormat = .aac
        options.copyAudioWhenPossible = false
        let scratch = FileManager.default.temporaryDirectory.appending(path: "nokren-transcribe-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        do {
            let outcome = try await MediaConverter(toolchain: toolchain).run(
                MediaConversionRequest(source: source, destinationDirectory: scratch, options: options)
            ) { _ in }
            guard let audio = outcome.outputs.first else {
                throw TranscriptionError.engineFailed(source.lastPathComponent, log: ["audio extraction produced no file"])
            }
            return Prepared(audioFile: audio, notes: [isVideo ? String(localized: "Audio was extracted from the video before transcription.")
                                                              : String(localized: "The audio was converted with ffmpeg first; WhisperKit can't read this container.")])
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            throw error
        }
    }
}
