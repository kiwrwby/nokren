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

        let base = Toolchain.discover().childEnvironment
        let proxiedEnvironment = BrowserDownloadSandbox.environment(base, proxy: lease.url, denoDirectory: folder.appending(path: "deno"))
        // Through the guard, even with the generic extractor on (as if a redirect had led here).
        let proxied = try await run(sandbox, ["-p", profile, ytdlp.path] + ytdlpArguments(target), environment: proxiedEnvironment)
        // Around the guard: no proxy, direct connection.
        let direct = try await run(sandbox, ["-p", profile, ytdlp.path] + ytdlpArguments(target), environment: base.filter { !$0.key.lowercased().hasSuffix("_proxy") })
        // The real configuration: generic extractor off, so the page is refused before any request.
        let restricted = try await run(sandbox, ["-p", profile, ytdlp.path] + BrowserDownloadSandbox.restrict(ytdlpArguments(target)), environment: proxiedEnvironment)

        #expect(proxied != 0 && direct != 0 && restricted != 0)
        #expect(server.received.count == baseline, "a confined run reached the local server: \(server.received.dropFirst(baseline))")
    }

    @Test func confinedRunsWriteOnlyWhereAllowedAndCantReadSecrets() async throws {
        let home = folder.appending(path: "home", directoryHint: .isDirectory)
        let secret = home.appending(path: ".ssh/id_ed25519")
        let notes = home.appending(path: "Documents/notes.txt")
        let tool = home.appending(path: "tools/data.txt")
        let outside = folder.appending(path: "outside", directoryHint: .isDirectory)
        let staging = home.appending(path: "Library/Caches/staging", directoryHint: .isDirectory)
        for directory in [secret.deletingLastPathComponent(), notes.deletingLastPathComponent(), tool.deletingLastPathComponent(), outside, staging] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        for file in [secret, notes, tool] { try Data("content".utf8).write(to: file) }
        defer { try? FileManager.default.removeItem(at: folder) }
        let profile = BrowserDownloadSandbox.profile(proxyPort: 1, writable: [staging], readable: [tool.deletingLastPathComponent()], home: home)
        let sandbox = BrowserDownloadSandbox.executable

        #expect(try await run(sandbox, ["-p", profile, "/usr/bin/touch", staging.appending(path: "ok").path]) == 0)
        #expect(try await run(sandbox, ["-p", profile, "/usr/bin/touch", outside.appending(path: "no").path]) != 0)
        #expect(!FileManager.default.fileExists(atPath: outside.appending(path: "no").path))
        // Nothing in the home folder is readable except the tools' folders and staging.
        #expect(try await run(sandbox, ["-p", profile, "/bin/cat", secret.path]) != 0)
        #expect(try await run(sandbox, ["-p", profile, "/bin/cat", notes.path]) != 0)
        #expect(try await run(sandbox, ["-p", profile, "/bin/cat", tool.path]) == 0)
        #expect(try await run(sandbox, ["-p", profile, "/bin/cat", staging.appending(path: "ok").path]) == 0)
        // Programs that would hand work to an unconfined process can't be started.
        #expect(try await run(sandbox, ["-p", profile, "/usr/bin/osascript", "-e", "return 1"]) != 0)
        #expect(try await run(sandbox, ["-p", profile, "/usr/bin/open", "-g", "-a", "Calculator"]) != 0)
    }

    /// An MCP client may start Nokren with $TMPDIR outside the folders the profile lets yt-dlp write to; the bootloader
    /// failed with "Could not create temporary directory".
    @Test func ytdlpStartsWhenTheCallersTemporaryFolderIsElsewhere() async throws {
        // Outside Foundation's temporary folder (/var/folders/…), which the profile allows.
        let elsewhere = URL(filePath: "/private/tmp/nokren-tmpdir-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: elsewhere)
        }
        let staging = folder.appending(path: "staging", directoryHint: .isDirectory)
        let profile = BrowserDownloadSandbox.profile(proxyPort: 1, writable: [staging, FileManager.default.temporaryDirectory],
                                                     readable: [ytdlp.deletingLastPathComponent()])
        var base = Toolchain.discover().childEnvironment
        base["TMPDIR"] = elsewhere.path
        let environment = BrowserDownloadSandbox.environment(base, proxy: "http://nokren:t@127.0.0.1:1", denoDirectory: folder.appending(path: "deno"))
        #expect(try await run(BrowserDownloadSandbox.executable, ["-p", profile, ytdlp.path, "--version"], environment: environment) == 0)
    }

    @Test func restrictionsSitBeforeTheURLAndTheTokenStaysOutOfLogs() {
        let restricted = BrowserDownloadSandbox.restrict(["--newline", "--", "https://a.example/v"])
        #expect(restricted == ["--newline", "--use-extractors", "default,-generic", "--no-cache-dir", "--", "https://a.example/v"])
        #expect(!restricted.joined().contains("nokren:"), "the token must not appear in arguments (ps shows them to other users)")
        #expect(BrowserDownloadSandbox.scrub(["ERROR: Unable to connect to proxy http://nokren:abc@127.0.0.1:9"], token: "abc") == ["ERROR: Unable to connect to proxy http://nokren:…@127.0.0.1:9"])
        let environment = BrowserDownloadSandbox.environment(["HTTPS_PROXY": "http://evil", "all_proxy": "x", "no_proxy": "*", "PATH": "/bin"],
                                                             proxy: "http://nokren:abc@127.0.0.1:9", denoDirectory: URL(filePath: "/tmp/d"))
        #expect(environment == ["PATH": "/bin", "DENO_DIR": "/tmp/d", "TMPDIR": FileManager.default.temporaryDirectory.path, "http_proxy": "http://nokren:abc@127.0.0.1:9", "https_proxy": "http://nokren:abc@127.0.0.1:9",
                                "HTTP_PROXY": "http://nokren:abc@127.0.0.1:9", "HTTPS_PROXY": "http://nokren:abc@127.0.0.1:9"])
    }
}
