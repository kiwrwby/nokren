import Foundation
import Observation

public struct NokrenSettings: Codable, Sendable, Equatable {
    public var downloadFolder: URL = .downloadsDirectory
    public var download = DownloadOptions()
    public var image = ImageConversionOptions()
    public var media = MediaConversionOptions()
    public var transcription = TranscriptionOptions()
    /// nil = write next to the original file.
    public var imageOutputFolder: URL?
    public var mediaOutputFolder: URL?
    public var transcriptionOutputFolder: URL?

    public init() {}

    /// Every field falls back to its default, so adding a setting doesn't reset the saved ones.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = NokrenSettings()
        downloadFolder = try container.decodeIfPresent(URL.self, forKey: .downloadFolder) ?? fallback.downloadFolder
        download = try container.decodeIfPresent(DownloadOptions.self, forKey: .download) ?? fallback.download
        image = try container.decodeIfPresent(ImageConversionOptions.self, forKey: .image) ?? fallback.image
        media = try container.decodeIfPresent(MediaConversionOptions.self, forKey: .media) ?? fallback.media
        transcription = try container.decodeIfPresent(TranscriptionOptions.self, forKey: .transcription) ?? fallback.transcription
        imageOutputFolder = try container.decodeIfPresent(URL.self, forKey: .imageOutputFolder)
        mediaOutputFolder = try container.decodeIfPresent(URL.self, forKey: .mediaOutputFolder)
        transcriptionOutputFolder = try container.decodeIfPresent(URL.self, forKey: .transcriptionOutputFolder)
    }

    public func imageDestination(for source: URL) -> URL {
        imageOutputFolder ?? source.deletingLastPathComponent()
    }

    public func mediaDestination(for source: URL) -> URL {
        mediaOutputFolder ?? source.deletingLastPathComponent()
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
