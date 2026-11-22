import Foundation

/// Native messaging host manifests: they tell a browser which executable to start for
/// `app.nokren.browser` and which extensions may start it.
public enum BridgeManifests {
    /// Gecko id from Extension/manifest.json (`browser_specific_settings.gecko.id`).
    public static let firefoxExtensionID = "browser@nokren.app"
    /// Derived from the public `key` in Extension/manifest.json, so unpacked builds keep this id.
    /// A store listing gets its own id, which must be added here.
    public static let chromiumExtensionIDs = ["jhpifcmdlajomioodlgboeipgonbcfel"]

    /// Browser profile roots under ~/Library/Application Support whose presence means the browser is
    /// installed for this user; each gets `NativeMessagingHosts/` inside.
    static let chromiumRoots = [
        "Google/Chrome", "Google/Chrome Beta", "Google/Chrome Canary", "Google/Chrome for Testing",
        "Chromium", "Microsoft Edge", "BraveSoftware/Brave-Browser", "Vivaldi", "Arc/User Data",
    ]

    public struct Location: Sendable, Equatable {
        public var browser: String
        public var file: URL
    }

    /// Where manifests go for the browsers present on this Mac. Firefox is always included: its folder
    /// is shared by every profile and harmless when Firefox is absent.
    public static func locations(home: URL = URL.applicationSupportDirectory) -> [Location] {
        var result = [Location(browser: "Firefox", file: home.appending(path: "Mozilla/NativeMessagingHosts/\(Bridge.hostName).json"))]
        for root in chromiumRoots where FileManager.default.fileExists(atPath: home.appending(path: root).path) {
            result.append(Location(browser: root, file: home.appending(path: "\(root)/NativeMessagingHosts/\(Bridge.hostName).json")))
        }
        return result
    }

    public static func firefoxManifest(host: URL) -> Data {
        encode(["name": Bridge.hostName, "description": "Nokren", "path": host.path, "type": "stdio",
                "allowed_extensions": [firefoxExtensionID]])
    }

    public static func chromiumManifest(host: URL) -> Data {
        encode(["name": Bridge.hostName, "description": "Nokren", "path": host.path, "type": "stdio",
                "allowed_origins": chromiumExtensionIDs.map { "chrome-extension://\($0)/" }])
    }

    /// Writes a manifest for each location. Returns the files written.
    @discardableResult
    public static func install(host: URL, at locations: [Location] = locations()) throws -> [URL] {
        try locations.map { location in
            try FileManager.default.createDirectory(at: location.file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = location.browser == "Firefox" ? firefoxManifest(host: host) : chromiumManifest(host: host)
            try data.write(to: location.file, options: .atomic)
            return location.file
        }
    }

    /// Removes manifests that point at `host` or at a helper that no longer exists. Another
    /// working Nokren copy keeps its registration; the folders stay (other apps' hosts live there).
    public static func uninstall(host: URL, at locations: [Location] = locations()) {
        for location in locations where FileManager.default.fileExists(atPath: location.file.path) {
            let registered = installedHost(at: location)
            if registered == nil || registered?.standardizedFileURL == host.standardizedFileURL || !isUsable(registered) {
                try? FileManager.default.removeItem(at: location.file)
            }
        }
    }

    public enum Registration: Equatable, Sendable {
        case missing
        case this
        /// Another Nokren copy's helper, still present.
        case other(URL)
        /// Points at a helper that is gone (app moved or deleted).
        case broken
    }

    public static func registration(at location: Location, host: URL) -> Registration {
        guard FileManager.default.fileExists(atPath: location.file.path) else { return .missing }
        guard let registered = installedHost(at: location), isUsable(registered) else { return .broken }
        return registered.standardizedFileURL == host.standardizedFileURL ? .this : .other(registered)
    }

    /// Writes a manifest where none exists or the registered helper is gone, so a rebuilt, updated
    /// or moved app keeps working without the user doing anything. A working registration of another
    /// copy is left alone; `install` switches deliberately. Returns the files written.
    @discardableResult
    public static func repair(host: URL, at locations: [Location] = locations()) throws -> [URL] {
        let stale = locations.filter { [.missing, .broken].contains(registration(at: $0, host: host)) }
        return try install(host: host, at: stale)
    }

    static func isUsable(_ host: URL?) -> Bool {
        guard let host else { return false }
        return FileManager.default.isExecutableFile(atPath: host.path)
    }

    /// An app started from a quarantined download runs from a randomized read-only copy
    /// (App Translocation); a manifest pointing there breaks on the next launch.
    public static func isTranslocated(_ host: URL) -> Bool {
        host.path.contains("/AppTranslocation/")
    }

    /// The host path a manifest points at, if one is installed there.
    public static func installedHost(at location: Location) -> URL? {
        guard let data = try? Data(contentsOf: location.file),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = object["path"] as? String else { return nil }
        return URL(filePath: path)
    }

    private static func encode(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }
}
