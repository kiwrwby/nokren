import AVFoundation
import Foundation

public struct Transcriber: Sendable {
    public var toolchain: Toolchain
    public var engine: any TranscriptionEngine

    public init(toolchain: Toolchain, engine: (any TranscriptionEngine)? = nil) {
        self.toolchain = toolchain
        self.engine = engine ?? WhisperKitEngine()
    }

    public func run(_ request: TranscriptionRequest, progress: @escaping @Sendable (JobProgress) -> Void) async throws -> JobOutcome {
        let options = request.options
        var notes: [String] = []

        try engine.checkAvailability()
        let prepared = try await extractAudioIfVideo(request.source, progress: progress)
        notes.append(contentsOf: prepared.notes)
        defer {
            if prepared.audioFile != request.source {
                try? FileManager.default.removeItem(at: prepared.audioFile.deletingLastPathComponent())
            }
        }

        let result = try await engine.transcribe(audioFile: prepared.audioFile, options: options, progress: progress)
        if options.language == .auto, let detected = result.language {
            notes.append("Detected language: \(detected.uppercased()).")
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
                case .txt: contents = TranscriptionExporter.text(result.segments)
                case .json: contents = TranscriptionExporter.json(result.segments, language: result.language, model: options.model)
                case .srt, .vtt: contents = TranscriptionExporter.subtitles(result.segments, format: format)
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
        return JobOutcome(outputs: outputs, outputBytes: outputs.compactMap(OutputFile.size(of:)).reduce(0, +), notes: notes)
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
            return Prepared(audioFile: audio, notes: [isVideo ? "Audio was extracted from the video before transcription."
                                                              : "The audio was converted with ffmpeg first; WhisperKit can't read this container."])
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            throw error
        }
    }
}
