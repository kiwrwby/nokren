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

/// The file names Settings offers; any other template is the person's own.
public enum FileNaming: CaseIterable, Sendable {
    case titleAndID, title, channelFolder

    public var template: String {
        // yt-dlp skips an item whose name is already taken, so without the ID playlist items are numbered.
        let numberedTitle = "%(playlist_index&{} - |)s%(title)s.%(ext)s"
        return switch self {
        case .titleAndID: DownloadOptions.defaultTemplate
        case .title: numberedTitle
        case .channelFolder: "%(channel,uploader,extractor)s/" + numberedTitle
        }
    }
}

/// `--sub-langs` as a list. A language is written "ru.*", which also takes its regional variants.
public struct SubtitleLanguages: Sendable, Equatable {
    public private(set) var tokens: [String]

    public init(_ text: String) {
        tokens = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    public var text: String { tokens.joined(separator: ",") }

    /// The language codes, or nil when the list has something else in it, such as "all" or "-live_chat".
    public var codes: [String]? {
        var codes: [String] = []
        for token in tokens {
            let code = token.hasSuffix(".*") ? String(token.dropLast(2)) : token
            guard (2...3).contains(code.count), code != "all", code.allSatisfy({ $0.isASCII && $0.isLowercase }) else { return nil }
            if !codes.contains(code) { codes.append(code) }
        }
        return codes
    }

    public func contains(_ code: String) -> Bool { tokens.contains(code) || tokens.contains("\(code).*") }

    /// The last entry stays: yt-dlp needs at least one.
    public mutating func toggle(_ code: String) {
        guard contains(code) else { return tokens.append("\(code).*") }
        let rest = tokens.filter { $0 != code && $0 != "\(code).*" }
        if !rest.isEmpty { tokens = rest }
    }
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
