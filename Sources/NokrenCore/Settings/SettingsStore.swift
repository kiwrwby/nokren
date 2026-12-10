import Foundation
import Observation

public struct NokrenSettings: Codable, Sendable, Equatable {
    public var downloadFolder: URL = .downloadsDirectory
    public var download = DownloadOptions()
    public var image = ImageConversionOptions()
    public var media = MediaConversionOptions()
    public var transcription = TranscriptionOptions()
    public var transcriptionModels = TranscriptionModelSettings()
    public var document = DocumentOptions()
    public var documentCache = DocumentCacheSettings()
    public var imageOutputFolder: URL?
    public var mediaOutputFolder: URL?
    public var transcriptionOutputFolder: URL?
    public var documentOutputFolder: URL?
    public var links = LinkSettings()
    /// On by default: the registration does nothing until the extension is installed.
    public var browserExtension = true
    public var presets = OperationPreset.defaults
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
        transcriptionModels = try container.decodeIfPresent(TranscriptionModelSettings.self, forKey: .transcriptionModels) ?? fallback.transcriptionModels
        imageOutputFolder = try container.decodeIfPresent(URL.self, forKey: .imageOutputFolder)
        mediaOutputFolder = try container.decodeIfPresent(URL.self, forKey: .mediaOutputFolder)
        transcriptionOutputFolder = try container.decodeIfPresent(URL.self, forKey: .transcriptionOutputFolder)
        document = try container.decodeIfPresent(DocumentOptions.self, forKey: .document) ?? fallback.document
        documentCache = try container.decodeIfPresent(DocumentCacheSettings.self, forKey: .documentCache) ?? fallback.documentCache
        documentOutputFolder = try container.decodeIfPresent(URL.self, forKey: .documentOutputFolder)
        links = try container.decodeIfPresent(LinkSettings.self, forKey: .links) ?? fallback.links
        browserExtension = try container.decodeIfPresent(Bool.self, forKey: .browserExtension) ?? fallback.browserExtension
        presets = (try? container.decodeIfPresent(LossyArray<OperationPreset>.self, forKey: .presets))?.elements ?? fallback.presets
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

    /// A preset step on one file, saved where that kind of result goes.
    public func spec(for step: OperationPreset.Step, file: URL) -> JobSpec {
        switch step {
        case .convertImage(let options):
            .convertImage(ImageConversionRequest(source: file, destinationDirectory: imageDestination(for: file), options: options))
        case .convertMedia(let options):
            .convertMedia(MediaConversionRequest(source: file, destinationDirectory: mediaDestination(for: file), options: options))
        case .transcribe(let options):
            .transcribe(TranscriptionRequest(source: file, destinationDirectory: transcriptionOutputFolder ?? file.deletingLastPathComponent(), options: options))
        case .convertDocument(let options):
            .convertDocument(DocumentConversionRequest(source: file, destinationDirectory: documentOutputFolder ?? file.deletingLastPathComponent(), options: options))
        }
    }
}

public struct LinkSettings: Codable, Sendable, Equatable {
    public var cleansClipboard = false
    public var exceptions: [String] = []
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
    nonisolated static let key = "settings.v1"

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
