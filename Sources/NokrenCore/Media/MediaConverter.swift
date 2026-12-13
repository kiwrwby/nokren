import Foundation

public enum MediaConversionError: Error, LocalizedError, DiagnosticError {
    case ffmpegMissing
    case unreadable(String)
    case noAudioStream(String)
    case noVideoStream(String)
    case encodeFailed(String, log: [String])

    public var errorDescription: String? {
        switch self {
        case .ffmpegMissing:
            String(localized: "ffmpeg is missing. Install it with Homebrew, or use the Tools pane in Settings.")
        case .unreadable(let name):
            String(localized: "“\(name)” doesn't look like a media file Nokren can read.")
        case .noAudioStream(let name):
            String(localized: "“\(name)” has no audio to extract.")
        case .noVideoStream(let name):
            String(localized: "“\(name)” has no video to convert.")
        case .encodeFailed(let name, _):
            String(localized: "ffmpeg couldn't convert “\(name)”.")
        }
    }

    public var log: [String] {
        if case .encodeFailed(_, let tail) = self { tail } else { [] }
    }
}

public struct MediaConverter: Sendable {
    public var toolchain: Toolchain

    public init(toolchain: Toolchain) {
        self.toolchain = toolchain
    }

    public func run(_ request: MediaConversionRequest, progress: @escaping @Sendable (JobProgress) -> Void) async throws -> JobOutcome {
        guard let ffmpeg = toolchain.ffmpeg else { throw MediaConversionError.ffmpegMissing }
        let name = request.source.lastPathComponent
        let probeURL = toolchain.ffprobe ?? Self.ffprobeNextTo(ffmpeg)
        let probe = try await Self.probe(request.source, ffprobe: probeURL)
        guard let duration = probe.duration, duration > 0 else { throw MediaConversionError.unreadable(name) }
        if request.options.purpose == .extractAudio, probe.audio == nil {
            throw MediaConversionError.noAudioStream(name)
        }
        // Cover art counts here: it is a picture stream, and ffmpeg can still make a video of it.
        if request.options.purpose == .convertVideo, !probe.hasVideoStream {
            throw MediaConversionError.noVideoStream(name)
        }

        let options = request.options
        let outputExtension = options.purpose == .extractAudio ? options.audioFormat.fileExtension : options.container.rawValue

        let staging: TemporaryFolder
        do {
            try FileManager.default.createDirectory(at: request.destinationDirectory, withIntermediateDirectories: true)
            staging = try TemporaryFolder(in: request.destinationDirectory)
        } catch {
            throw ImageConversionError.destinationUnavailable(request.destinationDirectory.path)
        }
        defer { staging.remove() }
        let temporary = staging.url.appending(path: "media.\(outputExtension)")

        progress(JobProgress(phase: "Preparing"))
        func encode(hardwareDecode: Bool) async throws -> ProcessResult {
            let tracker = MediaProgressTracker(duration: duration)
            let arguments = ["-hide_banner", "-nostdin", "-y"]
                + Self.arguments(request: request, probe: probe, hardwareDecode: hardwareDecode)
                + ["-progress", "pipe:1", "-nostats", temporary.path]
            return try await ProcessRunner.run(ffmpeg, arguments: arguments, holding: staging.childInput) { line in
                if let update = tracker.ingest(line) { progress(update) }
            }
        }
        var result = try await encode(hardwareDecode: true)
        // One damaged frame can break the VideoToolbox decoder for the rest of the file, where the software decoder
        // conceals the damage and finishes.
        if result.exitCode != 0, Self.arguments(request: request, probe: probe).contains("-hwaccel") {
            result = try await encode(hardwareDecode: false)
        }
        guard result.exitCode == 0 else {
            throw MediaConversionError.encodeFailed(name, log: result.stderrTail)
        }

        let baseName = request.source.deletingPathExtension().lastPathComponent
        let output: URL
        do {
            output = try OutputFile.commit(temporary, directory: request.destinationDirectory, baseName: baseName, fileExtension: outputExtension)
        } catch {
            throw ImageConversionError.destinationUnavailable(request.destinationDirectory.path)
        }
        var notes: [String] = []
        if options.purpose == .extractAudio, options.copyAudioWhenPossible,
           let audio = probe.audio, Self.canCopy(codec: audio.codecName, to: options.audioFormat) {
            notes.append(String(localized: "Audio was copied without re-encoding."))
        }
        if options.purpose == .convertVideo, Self.copiesVideo(request: request, probe: probe) {
            notes.append(String(localized: "Video was copied without re-encoding."))
        }
        return JobOutcome(
            outputs: [output],
            inputBytes: OutputFile.size(of: request.source),
            outputBytes: OutputFile.size(of: output),
            notes: notes
        )
    }

    public struct Probe: Sendable {
        public struct Stream: Sendable {
            public var codecType: String
            public var codecName: String
            public var width: Int?
            public var height: Int?
        }

        public var duration: Double?
        public var video: Stream?
        public var audio: Stream?
        public var frameRate: Double?
        /// Any video stream, cover art included, which `video` leaves out.
        public var hasVideoStream = false
    }

    public static func ffprobeNextTo(_ ffmpeg: URL) -> URL {
        ffmpeg.deletingLastPathComponent().appending(path: "ffprobe")
    }

    public static func probe(_ url: URL, ffprobe: URL) async throws -> Probe {
        // ffprobe prints JSON on stdout; collect it (ProcessRunner streams lines through callbacks).
        final class Lines: @unchecked Sendable { var lines: [String] = [] }
        let lines = Lines()
        let result = try await ProcessRunner.run(ffprobe, arguments: [
            "-v", "error", "-print_format", "json", "-show_format", "-show_streams", url.path,
        ]) { lines.lines.append($0) }
        guard result.exitCode == 0,
              let data = lines.lines.joined(separator: "\n").data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw MediaConversionError.unreadable(url.lastPathComponent) }
        return parseProbe(json)
    }

    static func parseProbe(_ json: [String: Any]) -> Probe {
        var probe = Probe()
        if let format = json["format"] as? [String: Any], let seconds = format["duration"] as? String {
            probe.duration = Double(seconds)
        }
        for case let stream as [String: Any] in (json["streams"] as? [[String: Any]] ?? []) {
            guard let type = stream["codec_type"] as? String, let codec = stream["codec_name"] as? String else { continue }
            if type == "video" { probe.hasVideoStream = true }
            let parsed = Probe.Stream(
                codecType: type,
                codecName: codec,
                width: stream["width"] as? Int,
                height: stream["height"] as? Int
            )
            switch type {
            case "video" where probe.video == nil && !codec.hasPrefix("mjpeg") && !codec.hasPrefix("png"):
                probe.video = parsed
                if let rate = stream["avg_frame_rate"] as? String { probe.frameRate = Self.rate(rate) }
                if probe.frameRate == nil, let rate = stream["r_frame_rate"] as? String { probe.frameRate = Self.rate(rate) }
            case "audio" where probe.audio == nil:
                probe.audio = parsed
            default: break
            }
        }
        return probe
    }

    static func rate(_ fraction: String) -> Double? {
        let parts = fraction.split(separator: "/")
        guard parts.count == 2, let denominator = Double(parts[1]), denominator > 0 else {
            return parts.count == 1 ? Double(parts[0]) : nil
        }
        return Double(parts[0]).map { $0 / denominator }
    }

    static func canCopy(codec: String, to format: MediaConversionOptions.AudioFormat) -> Bool {
        switch format {
        case .mp3: codec == "mp3"
        case .aac: codec == "aac"
        case .flac: codec == "flac"
        case .wav: codec.hasPrefix("pcm_") || codec == "adpcm"
        case .opus: codec == "opus"
        }
    }

    static func copyableVideoCodecs(in container: MediaConversionOptions.VideoContainer) -> Set<String> {
        switch container {
        case .mp4, .mov: ["h264", "hevc"]
        case .mkv: ["h264", "hevc", "vp8", "vp9", "av1"]
        case .webm: ["vp8", "vp9", "av1"]
        }
    }

    static func effectiveCodec(options: MediaConversionOptions) -> MediaConversionOptions.VideoCodec {
        options.codec.containers.contains(options.container) ? options.codec : .vp9
    }

    static func copiesVideo(request: MediaConversionRequest, probe: Probe) -> Bool {
        let options = request.options
        guard options.copyVideoWhenPossible, options.purpose == .convertVideo, let video = probe.video,
              copyableVideoCodecs(in: options.container).contains(video.codecName)
        else { return false }
        // A height cap can only be honored by re-encoding; don't upscale to reach it.
        if let cap = options.maxHeight, (video.height ?? 0) > cap { return false }
        return true
    }

    static func arguments(request: MediaConversionRequest, probe: Probe, hardwareDecode: Bool = true) -> [String] {
        let options = request.options
        var arguments = ["-i", request.source.path]
        switch options.purpose {
        case .extractAudio:
            arguments += ["-vn", "-map", "0:a:0"]
            if options.copyAudioWhenPossible, let audio = probe.audio, canCopy(codec: audio.codecName, to: options.audioFormat) {
                arguments += ["-c:a", "copy"]
            } else {
                arguments += ["-c:a", options.audioFormat.encoder!]
                if case .kilobitsPerSecond(let kbps) = options.audioQuality, !options.audioFormat.isLossless {
                    arguments += ["-b:a", "\(min(320, max(48, kbps)))k"]
                }
            }
        case .convertVideo:
            let codec = effectiveCodec(options: options)
            arguments += ["-map", "0:v:0", "-map", "0:a:0?"]
            if copiesVideo(request: request, probe: probe) {
                arguments += ["-c:v", "copy"]
            } else {
                // Hardware decode for the hardware encoders: same quality, about a quarter of ffmpeg's CPU time. Frames
                // come back to system memory, so scaling and autorotation still work; streams VideoToolbox can't
                // decode fall back to the software decoder.
                if hardwareDecode, codec != .vp9 { arguments.insert(contentsOf: ["-hwaccel", "videotoolbox"], at: 0) }
                arguments += ["-c:v", codec.ffmpegName]
                let targetHeight = options.maxHeight.flatMap { cap in min(cap, probe.video?.height ?? cap) } ?? probe.video?.height ?? 1080
                let targetWidth = probe.video.flatMap { Self.scaledWidth(for: $0, targetHeight: targetHeight) }
                    ?? Int((Double(targetHeight) * 16 / 9).rounded())
                if let bitrate = Self.videoBitrate(quality: options.videoQuality, codec: codec,
                                                    width: targetWidth, height: targetHeight, rate: probe.frameRate ?? 30) {
                    arguments += ["-b:v", bitrate]
                }
                if let cap = options.maxHeight, let height = probe.video?.height, height > cap {
                    // Keeps the aspect ratio; even dimensions are required by H.264-family encoders.
                    arguments += ["-vf", "scale=-2:\(cap)"]
                }
            }
            let audio = probe.audio
            if let audio, options.copyAudioWhenPossible, Self.audioFits(audio.codecName, in: options.container) {
                arguments += ["-c:a", "copy"]
            } else if audio != nil {
                if options.container == .webm {
                    // WebM rejects AAC; Opus is its native audio codec.
                    arguments += ["-c:a", "libopus", "-b:a", "128k"]
                } else {
                    arguments += ["-c:a", "aac", "-b:a", "192k"]
                }
            }
            if options.container == .mp4 || options.container == .mov {
                arguments += ["-movflags", "+faststart"]
            }
        }
        return arguments
    }

    static func audioFits(_ codec: String, in container: MediaConversionOptions.VideoContainer) -> Bool {
        switch container {
        case .mp4, .mov, .mkv: codec == "aac" || codec == "mp3" || codec == "flac" || codec == "opus" || codec.hasPrefix("pcm_")
        case .webm: codec == "opus" || codec == "vorbis"
        }
    }

    static func scaledWidth(for stream: Probe.Stream, targetHeight: Int) -> Int? {
        guard let width = stream.width, let height = stream.height, height > 0 else { return nil }
        return Int((Double(width) * Double(targetHeight) / Double(height)).rounded())
    }

    static func videoBitrate(quality: MediaConversionOptions.VideoQuality, codec: MediaConversionOptions.VideoCodec,
                             width: Int, height: Int, rate: Double) -> String? {
        guard width > 0, height > 0, rate > 0 else { return nil }
        let bits = Double(width * height) * rate * quality.bitsPerPixel(codec: codec)
        let kbps = Int((bits / 1000).rounded())
        return "\(min(80_000, max(500, kbps)))k"
    }
}

/// ffmpeg's `-progress` output is a block of `key=value` lines ended by `progress=`. One update per block keeps
/// the fraction and the speed together; separate updates made the speed flicker to zero on every tick.
final class MediaProgressTracker: @unchecked Sendable {
    private let duration: Double
    private var current = JobProgress()
    private var lastSize: Int64 = 0
    private var lastTime: Date

    init(duration: Double, now: Date = Date()) {
        self.duration = duration
        lastTime = now
    }

    func ingest(_ line: String, now: Date = Date()) -> JobProgress? {
        let parts = line.split(separator: "=", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let value = parts[1].trimmingCharacters(in: .whitespaces)
        switch parts[0] {
        case "out_time_us":
            if let microseconds = Double(value), duration > 0 {
                current.fraction = min(1, max(0, microseconds / 1_000_000 / duration))
            }
        case "total_size":
            if let bytes = Int64(value) { updateRate(bytes: bytes, now: now) }
        case "progress":
            return current
        default:
            break
        }
        return nil
    }

    private func updateRate(bytes: Int64, now: Date) {
        current.bytesDone = bytes
        let elapsed = now.timeIntervalSince(lastTime)
        guard elapsed >= 0.5 else { return }
        // ffmpeg's muxer holds output back in bursts: an interval without growth says nothing about speed.
        let rate = Double(bytes - lastSize) / elapsed
        current.bytesPerSecond = rate > 0 ? rate : nil
        lastSize = bytes
        lastTime = now
    }
}
