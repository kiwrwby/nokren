import Foundation

public struct MediaConversionRequest: Codable, Sendable, Hashable {
    public var source: URL
    public var destinationDirectory: URL
    public var options: MediaConversionOptions

    public init(source: URL, destinationDirectory: URL, options: MediaConversionOptions) {
        self.source = source
        self.destinationDirectory = destinationDirectory
        self.options = options
    }
}

public struct MediaConversionOptions: Codable, Sendable, Hashable {
    public enum Purpose: String, Codable, Sendable, Hashable, CaseIterable {
        case extractAudio, convertVideo
    }

    public enum AudioFormat: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
        case mp3, aac, flac, wav, opus

        public var id: String { rawValue }

        public var fileExtension: String { self == .aac ? "m4a" : rawValue }
        public var isLossless: Bool { self == .flac || self == .wav }
        var encoder: String? {
            switch self {
            case .mp3: "libmp3lame"
            case .aac: "aac"
            case .flac: "flac"
            case .wav: "pcm_s16le"
            case .opus: "libopus"
            }
        }
    }

    public enum AudioQuality: Codable, Sendable, Hashable {
        case kilobitsPerSecond(Int)
        case lossless

        public static let standard = AudioQuality.kilobitsPerSecond(192)
    }

    public enum VideoContainer: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
        case mp4, mkv, webm, mov

        public var id: String { rawValue }
    }

    public enum VideoCodec: String, Codable, Sendable, Hashable, CaseIterable {
        case h264, hevc, vp9

        /// VideoToolbox hardware for H.264/HEVC; VP9 has no VideoToolbox encoder and goes through libvpx.
        var ffmpegName: String {
            switch self {
            case .h264: "h264_videotoolbox"
            case .hevc: "hevc_videotoolbox"
            case .vp9: "libvpx-vp9"
            }
        }

        public var containers: Set<VideoContainer> {
            switch self {
            case .h264, .hevc: [.mp4, .mov, .mkv]
            case .vp9: [.webm, .mkv]
            }
        }
    }

    public enum VideoQuality: String, Codable, Sendable, Hashable, CaseIterable {
        case high, balanced, compact

        func bitsPerPixel(codec: VideoCodec) -> Double {
            let base: Double = switch self {
            case .high: 0.12
            case .balanced: 0.08
            case .compact: 0.05
            }
            let factor = codec == .hevc ? 0.7 : (codec == .vp9 ? 0.6 : 1)
            return base * factor
        }
    }

    public var purpose: Purpose = .extractAudio
    public var audioFormat: AudioFormat = .aac
    public var audioQuality: AudioQuality = .standard
    public var container: VideoContainer = .mp4
    public var codec: VideoCodec = .h264
    public var videoQuality: VideoQuality = .balanced
    /// Never upscales.
    public var maxHeight: Int?
    /// Remux instead of re-encoding when the existing stream already fits the target. Default for audio
    /// extraction; for video it trades compatibility for speed and is opt-in.
    public var copyAudioWhenPossible = true
    public var copyVideoWhenPossible = false

    public init() {}
}
