import Foundation

public struct DownloadOptions: Codable, Sendable, Hashable {
    public enum Mode: String, Codable, Sendable, CaseIterable {
        case video, audio
    }

    public enum AudioFormat: String, Codable, Sendable, CaseIterable {
        /// Keep the source audio stream as-is (only remuxed), no quality loss.
        case original, m4a, mp3, opus, flac
    }

    public var mode: Mode = .video
    /// Upper bound for video height; nil = best available.
    public var maxHeight: Int?
    /// Prefer H.264/AAC in MP4 so the file plays everywhere (QuickTime, iOS, old TVs). Picks streams, never transcodes.
    /// On by default: the best streams are usually AV1 or VP9 in WebM, which QuickTime can't open. YouTube offers
    /// H.264 up to 1080p, so 4K needs this off.
    public var preferCompatible = true
    public var audioFormat: AudioFormat = .original
    public var subtitles = false
    /// yt-dlp `--sub-langs` syntax, e.g. "en.*,ru.*".
    public var subtitleLanguages = "en.*,ru.*"
    /// Off: a `watch?v=…&list=…` link downloads only that video. A link to a playlist page downloads the playlist either way.
    public var allowPlaylist = false
    /// At most this many items from a playlist (`--playlist-items 1:N`); nil = all. MCP downloads use 1:
    /// `--no-playlist` doesn't stop a link that is only a playlist.
    public var maxItems: Int?
    /// yt-dlp output template, relative to the destination folder.
    public var filenameTemplate = DownloadOptions.defaultTemplate

    public static let defaultTemplate = "%(title)s [%(id)s].%(ext)s"

    public init() {}
}

public struct DownloadRequest: Codable, Sendable, Hashable {
    public var url: URL
    public var destination: URL
    public var options: DownloadOptions
    /// Sent by the browser extension or an MCP client: the URL comes from a web page or a model, so the
    /// run is confined (`BrowserDownloadSandbox`). Kept in history so a retry is confined the same way.
    /// The name predates MCP; it is a stored Codable key.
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
