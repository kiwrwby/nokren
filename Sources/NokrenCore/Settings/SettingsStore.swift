import Foundation
import Observation

public struct NokrenSettings: Codable, Sendable, Equatable {
    public var downloadFolder: URL = .downloadsDirectory
    public var download = DownloadOptions()
    public var image = ImageConversionOptions()
    public var media = MediaConversionOptions()
    /// nil = write next to the original file.
    public var imageOutputFolder: URL?
    public var mediaOutputFolder: URL?

    public init() {}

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
