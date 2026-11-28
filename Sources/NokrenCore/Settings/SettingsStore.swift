import Foundation
import Observation

public struct NokrenSettings: Codable, Sendable, Equatable {
    public var downloadFolder: URL = .downloadsDirectory
    public var download = DownloadOptions()
    public var image = ImageConversionOptions()
    public var media = MediaConversionOptions()
    public var transcription = TranscriptionOptions()
    public var document = DocumentOptions()
    public var documentCache = DocumentCacheSettings()
    /// nil = write next to the original file.
    public var imageOutputFolder: URL?
    public var mediaOutputFolder: URL?
    public var transcriptionOutputFolder: URL?
    public var documentOutputFolder: URL?
    public var links = LinkSettings()
    /// Serve the browser extension and keep its native host registered. On by default: the
    /// registration does nothing until the extension is installed.
    public var browserExtension = true
    /// Which changes of defaults saved settings already went through. 2: Prefer MP4 on (2026-11).
    var defaultsRevision = 2

    public init() {}

    /// Every field falls back to its default, so adding a setting doesn't reset the saved ones.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = NokrenSettings()
        downloadFolder = try container.decodeIfPresent(URL.self, forKey: .downloadFolder) ?? fallback.downloadFolder
        download = try container.decodeIfPresent(DownloadOptions.self, forKey: .download) ?? fallback.download
        // Whole Playlist is chosen per download in the sheet. Saved settings say `true` because that was the default
        // until 2026-11, and restoring it would turn every watch link opened from a playlist into a playlist download.
        download.allowPlaylist = false
        image = try container.decodeIfPresent(ImageConversionOptions.self, forKey: .image) ?? fallback.image
        media = try container.decodeIfPresent(MediaConversionOptions.self, forKey: .media) ?? fallback.media
        transcription = try container.decodeIfPresent(TranscriptionOptions.self, forKey: .transcription) ?? fallback.transcription
        imageOutputFolder = try container.decodeIfPresent(URL.self, forKey: .imageOutputFolder)
        mediaOutputFolder = try container.decodeIfPresent(URL.self, forKey: .mediaOutputFolder)
        transcriptionOutputFolder = try container.decodeIfPresent(URL.self, forKey: .transcriptionOutputFolder)
        document = try container.decodeIfPresent(DocumentOptions.self, forKey: .document) ?? fallback.document
        documentCache = try container.decodeIfPresent(DocumentCacheSettings.self, forKey: .documentCache) ?? fallback.documentCache
        documentOutputFolder = try container.decodeIfPresent(URL.self, forKey: .documentOutputFolder)
        links = try container.decodeIfPresent(LinkSettings.self, forKey: .links) ?? fallback.links
        browserExtension = try container.decodeIfPresent(Bool.self, forKey: .browserExtension) ?? fallback.browserExtension
        // Settings saved before revision 2 say Prefer MP4 off because that was the default, not a choice.
        if try container.decodeIfPresent(Int.self, forKey: .defaultsRevision) ?? 1 < 2 {
            download.preferCompatible = true
        }
    }

    public func imageDestination(for source: URL) -> URL {
        imageOutputFolder ?? source.deletingLastPathComponent()
    }

    public func mediaDestination(for source: URL) -> URL {
        mediaOutputFolder ?? source.deletingLastPathComponent()
    }
}

public struct LinkSettings: Codable, Sendable, Equatable {
    /// Opt-in: replace copied links with their cleaned form.
    public var cleansClipboard = false
    /// Hosts never cleaned, as typed by the user (`example.com`).
    public var exceptions: [String] = []
    /// Extra parameter names to remove everywhere (`ref`, `campaign_*`).
    public var extraParameters: [String] = []

    public init() {}

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cleansClipboard = try container.decodeIfPresent(Bool.self, forKey: .cleansClipboard) ?? false
        exceptions = try container.decodeIfPresent([String].self, forKey: .exceptions) ?? []
        extraParameters = try container.decodeIfPresent([String].self, forKey: .extraParameters) ?? []
    }

    public var cleaner: LinkCleaner {
        LinkCleaner(rules: LinkRules.standard.adding(exceptions: exceptions, parameters: extraParameters))
    }
}

@MainActor
@Observable
public final class SettingsStore {
    public var settings: NokrenSettings {
        didSet { if settings != oldValue { save() } }
    }

    @ObservationIgnored private let defaults: UserDefaults
    // Bump the key when a change can't decode old data; until then, add fields with defaults via a custom decoder.
    static let key = "settings.v1"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key), let saved = try? JSONDecoder().decode(NokrenSettings.self, from: data) {
            settings = saved
        } else {
            settings = NokrenSettings()
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
