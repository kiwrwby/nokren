import Foundation

public struct DownloadOptions: Codable, Sendable, Hashable {
    public enum Mode: String, Codable, Sendable, CaseIterable {
        case video, audio
    }

    public enum AudioFormat: String, Codable, Sendable, CaseIterable {
        case original, m4a, mp3, opus, flac
    }

    public var mode: Mode = .video
    public var maxHeight: Int?
    /// Picks streams, never transcodes. On by default: the best streams are usually AV1 or VP9 in WebM, which
    /// QuickTime can't open.
    public var preferCompatible = true
    public var audioFormat: AudioFormat = .original
    public var subtitles = false
    public var subtitleLanguages = "en.*,ru.*"
    /// A link to a playlist page downloads the playlist either way.
    public var allowPlaylist = false
    /// MCP downloads use 1: `--no-playlist` doesn't stop a link that is only a playlist.
    public var maxItems: Int?
    public var filenameTemplate = DownloadOptions.defaultTemplate

    public static let defaultTemplate = "%(title)s [%(id)s].%(ext)s"

    public init() {}
}

public struct DownloadRequest: Codable, Sendable, Hashable {
    public var url: URL
    public var destination: URL
    public var options: DownloadOptions
    /// Set for browser and MCP downloads, so the run (and a retry from history) is confined. The name predates
    /// MCP; it is a stored Codable key.
    public var fromBrowser: Bool

    public init(url: URL, destination: URL, options: DownloadOptions = DownloadOptions(), fromBrowser: Bool = false) {
        self.url = url
        self.destination = destination
        self.options = options
        self.fromBrowser = fromBrowser
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try container.decode(URL.self, forKey: .url)
        destination = try container.decode(URL.self, forKey: .destination)
        options = try container.decode(DownloadOptions.self, forKey: .options)
        fromBrowser = try container.decodeIfPresent(Bool.self, forKey: .fromBrowser) ?? false
    }
}
