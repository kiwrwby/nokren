import CryptoKit
import Foundation

/// Resolved fresh before each job, never persisted.
public struct Toolchain: Sendable, Equatable {
    public var ytdlp: URL?
    public var ffmpeg: URL?
    public var ffprobe: URL?
    public var jsRuntime: JSRuntime?

    public struct JSRuntime: Sendable, Equatable {
        public var name: String
        public var url: URL
    }

    /// Nokren-managed binaries take priority over system ones so updates are under our control.
    public static var managedDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Nokren/bin", directoryHint: .isDirectory)
    }

    public static func discover(managedDirectory: URL = Toolchain.managedDirectory) -> Toolchain {
        let systemPath = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        let directories = [managedDirectory.path, "/opt/homebrew/bin", "/usr/local/bin"] + systemPath

        func find(_ name: String) -> URL? {
            for directory in directories {
                let candidate = URL(filePath: directory).appending(path: name)
                if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
            }
            return nil
        }

        let js = ["deno", "node", "bun"].lazy.compactMap { name in find(name).map { JSRuntime(name: name, url: $0) } }.first
        return Toolchain(ytdlp: find("yt-dlp"), ffmpeg: find("ffmpeg"), ffprobe: find("ffprobe"), jsRuntime: js)
    }

    /// Homebrew's own `brew`, at its standard prefix for each architecture.
    public static var homebrew: URL? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].map { URL(filePath: $0) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// `brew install <formula>` without prompts; ffmpeg isn't bundled (see docs/dependencies.md), so this is the
    /// one-click route when the user already has Homebrew.
    public static func installWithHomebrew(_ formula: String, brew: URL? = homebrew,
                                           progress: @escaping @Sendable (String) -> Void = { _ in }) async throws {
        guard let brew else { throw ToolInstallError.homebrewMissing }
        var environment = ProcessInfo.processInfo.environment
        environment["NONINTERACTIVE"] = "1"
        environment["HOMEBREW_NO_ENV_HINTS"] = "1"
        // Updating every tap first takes longer than the install; the bottle comes from the user's current index.
        environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        environment["PATH"] = brew.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        let result = try await ProcessRunner.run(brew, arguments: ["install", formula], environment: environment,
                                                 onStdout: { line in if line.hasPrefix("==>") { progress(String(line.dropFirst(4))) } })
        guard result.exitCode == 0 else {
            throw ToolInstallError.homebrewFailed(result.stderrTail.last(where: { !$0.isEmpty }) ?? "exit code \(result.exitCode)")
        }
    }

    /// PATH for child processes: GUI apps start with a minimal PATH that lacks Homebrew.
    var childEnvironment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let extra = [ffmpeg, jsRuntime?.url].compactMap { $0?.deletingLastPathComponent().path }
        environment["PATH"] = (extra + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]).joined(separator: ":")
        environment["LC_ALL"] = "en_US.UTF-8"
        return environment
    }
}

public enum ToolInstallError: Error, LocalizedError, Equatable {
    case badResponse(Int)
    case checksumMissing
    case checksumMismatch
    case verificationFailed(String)
    case homebrewMissing
    case homebrewFailed(String)

    public var errorDescription: String? {
        switch self {
        case .badResponse(let code): String(localized: "GitHub returned HTTP \(code).")
        case .checksumMissing: String(localized: "The release does not list a checksum for yt-dlp_macos.")
        case .checksumMismatch: String(localized: "The downloaded yt-dlp does not match the published checksum. Nothing was installed.")
        case .verificationFailed(let output): String(localized: "The downloaded yt-dlp does not run: \(output)")
        case .homebrewMissing: String(localized: "Homebrew isn't installed. Install it from brew.sh, or install ffmpeg another way.")
        case .homebrewFailed(let line): String(localized: "Homebrew couldn't install it: \(line)")
        }
    }
}

public enum YTDLPInstaller {
    static let assetName = "yt-dlp_macos"

    @discardableResult
    public static func install(into directory: URL = Toolchain.managedDirectory, session: URLSession = .shared) async throws -> String {
        // Resolve "latest" once, so the checksum file and the binary come from the same release.
        let base = try await pinnedReleaseBase(session: session)
        let sums = try await fetch(base.appending(path: "SHA2-256SUMS"), session: session)
        guard let expected = expectedChecksum(in: String(decoding: sums, as: UTF8.self), asset: assetName) else {
            throw ToolInstallError.checksumMissing
        }
        let binary = try await fetch(base.appending(path: assetName), session: session)
        let actual = SHA256.hash(data: binary).map { String(format: "%02x", $0) }.joined()
        guard actual == expected else { throw ToolInstallError.checksumMismatch }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let staged = directory.appending(path: ".yt-dlp-\(UUID().uuidString)")
        try binary.write(to: staged)
        defer { try? FileManager.default.removeItem(at: staged) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)

        let version = try await runVersion(staged)
        // Atomic replace: a running job keeps its open inode, new jobs see the new binary.
        let target = directory.appending(path: "yt-dlp")
        guard rename(staged.path, target.path) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target.path])
        }
        return version
    }

    static func pinnedReleaseBase(session: URLSession) async throws -> URL {
        var request = URLRequest(url: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest")!)
        request.httpMethod = "HEAD"
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ToolInstallError.badResponse((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        guard let final = http.url, final.pathComponents.count >= 2, final.pathComponents[final.pathComponents.count - 2] == "tag" else {
            throw ToolInstallError.badResponse(http.statusCode)
        }
        return URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/")!.appending(path: final.lastPathComponent)
    }

    public static func installedVersion(of ytdlp: URL) async throws -> String {
        try await runVersion(ytdlp)
    }

    static func expectedChecksum(in sums: String, asset: String) -> String? {
        for line in sums.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count == 2, parts[1] == asset { return parts[0].lowercased() }
        }
        return nil
    }

    private static func fetch(_ url: URL, session: URLSession) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw ToolInstallError.badResponse(code) }
        return data
    }

    private static func runVersion(_ binary: URL) async throws -> String {
        let output = LineCollector()
        let result = try await withThrowingTaskGroup(of: ProcessResult?.self) { group in
            group.addTask { try await ProcessRunner.run(binary, arguments: ["--version"], onStdout: { output.append($0) }) }
            // First launch of the onefile build unpacks itself; 60 s is generous, a hang is not.
            group.addTask { try await Task.sleep(for: .seconds(60)); return nil }
            let first = try await group.next() ?? nil
            group.cancelAll()
            guard let first else { throw ToolInstallError.verificationFailed("timed out") }
            return first
        }
        let version = output.lines.first?.trimmingCharacters(in: .whitespaces) ?? ""
        guard result.exitCode == 0, !version.isEmpty else {
            throw ToolInstallError.verificationFailed(result.stderrTail.joined(separator: "\n"))
        }
        return version
    }
}

final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    private let limit: Int

    init(limit: Int = .max) { self.limit = limit }

    func append(_ line: String) {
        lock.withLock {
            storage.append(line)
            if storage.count > limit { storage.removeFirst(storage.count - limit) }
        }
    }

    var lines: [String] { lock.withLock { storage } }
}
