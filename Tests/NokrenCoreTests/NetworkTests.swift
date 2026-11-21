import Foundation
import Testing
@testable import NokrenCore

/// Real yt-dlp against YouTube. Opt-in: NOKREN_NETWORK_TESTS=1 swift test --filter NetworkTests
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NOKREN_NETWORK_TESTS"] == "1"), .serialized)
struct NetworkTests {
    let tools = Toolchain.discover()

    /// All live descendants of this test process. (`pgrep -f` can't be used: macOS truncates long argument lists.)
    func descendants(of root: pid_t = getpid()) throws -> [pid_t] {
        var result: [pid_t] = []
        var frontier = [root]
        while let parent = frontier.popLast() {
            let pgrep = Process()
            pgrep.executableURL = URL(filePath: "/usr/bin/pgrep")
            pgrep.arguments = ["-P", String(parent)]
            let pipe = Pipe()
            pgrep.standardOutput = pipe
            try pgrep.run()
            pgrep.waitUntilExit()
            let children = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .split(separator: "\n").compactMap { pid_t($0) }.filter { $0 != pgrep.processIdentifier }
            result += children
            frontier += children
        }
        return result
    }

    @Test func cancelStopsEveryYTDLPProcessAndCleansStaging() async throws {
        try #require(tools.ytdlp != nil, "yt-dlp not installed")
        let root = FileManager.default.temporaryDirectory.appending(path: "nokren-net-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        // ~10 min CC-BY video, large enough to still be downloading after a few seconds.
        let request = DownloadRequest(url: URL(string: "https://www.youtube.com/watch?v=aqz-KE-bpKQ")!, destination: root.appending(path: "dest"))
        let downloader = Downloader(toolchain: tools, stagingRoot: root.appending(path: "staging"))
        let staging = root.appending(path: "staging").appending(path: Downloader.stagingName(for: request))

        let task = Task { try await downloader.run(request) { _ in } }
        try await Task.sleep(for: .seconds(8))
        #expect(try descendants().count >= 2, "yt-dlp bootloader + Python child should be running")
        let cancelledAt = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - cancelledAt < .seconds(8))
        try await Task.sleep(for: .seconds(1))
        #expect(try descendants().isEmpty, "no orphaned yt-dlp/ffmpeg")
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }
}
