import AVFoundation
import Foundation

/// The job-facing transcription pipeline: probe the source, pull the audio out of video files with
/// the existing ffmpeg path, transcribe through the engine, and export the selected formats next to
/// the original (or the configured folder). The source file is never modified.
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
        return JobOutcome(outputs: outputs, inputBytes: OutputFile.size(of: request.source), notes: notes)
    }

    private struct Prepared: Sendable {
        var audioFile: URL
        var notes: [String]
    }

    /// ffprobe gates the input; video sources, and audio in containers AVAudioFile can't open (audio-only
    /// WebM, Matroska), get their audio pulled out into a scratch folder first. Other audio files go to
    /// WhisperKit directly. Returns the file to transcribe and notes.
    private func extractAudioIfVideo(_ source: URL, progress: @escaping @Sendable (JobProgress) -> Void) async throws -> Prepared {
        guard let ffmpeg = toolchain.ffmpeg else { throw MediaConversionError.ffmpegMissing }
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
