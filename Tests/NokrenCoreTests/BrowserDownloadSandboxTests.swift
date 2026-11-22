import Foundation
import Testing
@testable import NokrenCore

/// The browser download boundary with the real yt-dlp: a local service must not be reachable,
/// whether through the proxy, around it, or through the generic extractor.
@Suite(.serialized, .enabled(if: Toolchain.discover().ytdlp != nil && BrowserDownloadSandbox.isAvailable))
struct BrowserDownloadSandboxTests {
    let ytdlp = Toolchain.discover().ytdlp!
    let folder = FileManager.default.temporaryDirectory.appending(path: "nokren-sbx-\(UUID().uuidString)", directoryHint: .isDirectory)

    func run(_ executable: URL, _ arguments: [String], environment: [String: String]? = nil) async throws -> Int32 {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try await ProcessRunner.run(executable, arguments: arguments, environment: environment ?? Toolchain.discover().childEnvironment,
                                           workingDirectory: folder, onStdout: { _ in }).exitCode
    }

    func ytdlpArguments(_ url: String, extra: [String] = []) -> [String] {
        ["--ignore-config", "--no-cache-dir", "--paths", folder.path, "--socket-timeout", "5", "--retries", "0"] + extra + ["--", url]
    }

    @Test func aLocalServiceIsUnreachableFromAConfinedRun() async throws {
        let server = try RecordingServer()
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: folder)
        }
        let target = "http://127.0.0.1:\(server.port)/clip.mp4"

        // Control: unconfined, yt-dlp's generic extractor fetches the local URL. Proves the server
        // would notice a request.
        _ = try await run(ytdlp, ytdlpArguments(target))
        #expect(!server.received.isEmpty, "control run never reached the server; the test can't detect anything")
        let baseline = server.received.count

        let lease = try await EgressGuard.shared.lease()
        defer { EgressGuard.shared.release(lease) }
        let profile = BrowserDownloadSandbox.profile(proxyPort: lease.port, writable: [folder, FileManager.default.temporaryDirectory])
        let sandbox = BrowserDownloadSandbox.executable

        // Through the guard, even with the generic extractor on (as if a redirect had led here).
        let proxied = try await run(sandbox, ["-p", profile, ytdlp.path] + ytdlpArguments(target, extra: ["--proxy", lease.url]))
        // Around the guard: no proxy, direct connection.
        let direct = try await run(sandbox, ["-p", profile, ytdlp.path] + ytdlpArguments(target))
        // The real configuration: generic extractor off, so the page is refused before any request.
        let restricted = try await run(sandbox, ["-p", profile, ytdlp.path] + BrowserDownloadSandbox.restrict(ytdlpArguments(target), proxy: lease.url))

        #expect(proxied != 0 && direct != 0 && restricted != 0)
        #expect(server.received.count == baseline, "a confined run reached the local server: \(server.received.dropFirst(baseline))")
    }

    @Test func confinedRunsWriteOnlyWhereAllowedAndCantReadSecrets() async throws {
        let home = folder.appending(path: "home", directoryHint: .isDirectory)
        let secret = home.appending(path: ".ssh/id_ed25519")
        let outside = folder.appending(path: "outside", directoryHint: .isDirectory)
        let staging = folder.appending(path: "staging", directoryHint: .isDirectory)
        for directory in [secret.deletingLastPathComponent(), outside, staging] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data("PRIVATE KEY".utf8).write(to: secret)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profile = BrowserDownloadSandbox.profile(proxyPort: 1, writable: [staging], home: home)
        let sandbox = BrowserDownloadSandbox.executable

        #expect(try await run(sandbox, ["-p", profile, "/usr/bin/touch", staging.appending(path: "ok").path]) == 0)
        #expect(try await run(sandbox, ["-p", profile, "/usr/bin/touch", outside.appending(path: "no").path]) != 0)
        #expect(!FileManager.default.fileExists(atPath: outside.appending(path: "no").path))
        #expect(try await run(sandbox, ["-p", profile, "/bin/cat", secret.path]) != 0)
    }

    @Test func restrictionsSitBeforeTheURLAndTheTokenStaysOutOfLogs() {
        let restricted = BrowserDownloadSandbox.restrict(["--newline", "--", "https://a.example/v"], proxy: "http://nokren:abc@127.0.0.1:9")
        #expect(restricted == ["--newline", "--use-extractors", "default,-generic", "--proxy", "http://nokren:abc@127.0.0.1:9", "--no-cache-dir", "--", "https://a.example/v"])
        #expect(BrowserDownloadSandbox.scrub(["ERROR: Unable to connect to proxy http://nokren:abc@127.0.0.1:9"], token: "abc") == ["ERROR: Unable to connect to proxy http://nokren:…@127.0.0.1:9"])
        let environment = BrowserDownloadSandbox.environment(["HTTPS_PROXY": "http://evil", "all_proxy": "x", "PATH": "/bin"], denoDirectory: URL(filePath: "/tmp/d"))
        #expect(environment == ["PATH": "/bin", "DENO_DIR": "/tmp/d"])
    }
}
