import Foundation
import Testing
@testable import NokrenCore

/// Real yt-dlp against YouTube and real Hugging Face model downloads. Opt-in: NOKREN_NETWORK_TESTS=1 swift test --filter NetworkTests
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

    /// The descendants working inside `folder`: yt-dlp runs in its staging folder, so a test that starts processes of
    /// its own at the same time (the sandbox tests, ffmpeg in the media tests) isn't counted.
    func descendants(workingIn folder: URL) throws -> [pid_t] {
        let root = folder.resolvingSymlinksInPath().path
        let real = realpath(folder.path, nil).map { defer { free($0) }; return String(cString: $0) } ?? root
        return try descendants().filter { pid in
            let lsof = Process()
            lsof.executableURL = URL(filePath: "/usr/sbin/lsof")
            lsof.arguments = ["-a", "-p", String(pid), "-d", "cwd", "-Fn"]
            let pipe = Pipe()
            lsof.standardOutput = pipe
            lsof.standardError = FileHandle.nullDevice
            guard (try? lsof.run()) != nil else { return false }
            lsof.waitUntilExit()
            let cwd = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .split(separator: "\n").first { $0.hasPrefix("n") }.map { String($0.dropFirst()) } ?? ""
            return cwd.hasPrefix(real) || cwd.hasPrefix(root)
        }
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
        #expect(try descendants(workingIn: root).count >= 2, "yt-dlp bootloader + Python child should be running")
        let cancelledAt = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - cancelledAt < .seconds(8))
        try await Task.sleep(for: .seconds(1))
        #expect(try descendants(workingIn: root).isEmpty, "no orphaned yt-dlp/ffmpeg")
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    /// The Hub listing the download plans from: the real base model and its tokenizer.
    @Test func planListsModelAndTokenizerWithExactSizes() async throws {
        let plan = try await TranscriptionModel.plan("openai_whisper-base")
        #expect(plan.files.contains { $0.path == "openai_whisper-base/config.json" })
        #expect(plan.files.filter { $0.repo == "openai/whisper-base" }.map(\.path).sorted() == ["tokenizer.json", "tokenizer_config.json"])
        #expect((140_000_000...160_000_000).contains(plan.totalBytes), "\(plan.totalBytes)")
    }

    /// Real download of the base model into a temporary store: byte progress only rises and ends at 1, and
    /// the installed folder has everything WhisperKit loads. Never touches the user's model store.
    @Test func downloadInstallsIntoTheGivenStoreWithByteProgress() async throws {
        let store = FileManager.default.temporaryDirectory.appending(path: "nokren-models-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: store) }
        let seen = Fractions()
        let folder = try await TranscriptionModel.download("openai_whisper-base", store: store) { seen.append($0) }
        #expect(folder.deletingLastPathComponent().standardizedFileURL == store.standardizedFileURL)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(Set(["config.json", "tokenizer.json", "tokenizer_config.json", "AudioEncoder.mlmodelc", "TextDecoder.mlmodelc"]).isSubset(of: names))
        let values = seen.values
        #expect(values.last == 1)
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 }, "progress went backwards")
        // The Hub reports every 10 MB chunk (~7% of base). File-count progress used to sit still for the whole weight.bin.
        let largestStep = zip(values, values.dropFirst()).map { $1 - $0 }.max() ?? 1
        #expect(largestStep < 0.1, "progress should advance by bytes, largest step \(largestStep): \(values)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.path) == ["openai_whisper-base"], "no staging left in the store")
    }

    @Test func downloadOverTheLimitFetchesNothing() async throws {
        let store = FileManager.default.temporaryDirectory.appending(path: "nokren-models-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: store) }
        await #expect(throws: TranscriptionError.self) {
            try await TranscriptionModel.download("openai_whisper-base", maxBytes: 10_000_000, store: store)
        }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: store.path))?.isEmpty ?? true)
    }

    /// Cancelled once bytes flow: nothing installed, and the transfer stops within seconds.
    @Test func cancelledModelDownloadInstallsNothing() async throws {
        let store = FileManager.default.temporaryDirectory.appending(path: "nokren-models-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: store) }
        let flowing = Flag()
        let download = Task { try await TranscriptionModel.download("openai_whisper-small", store: store) { if $0 >= 0.02 { flowing.set() } } }
        for _ in 0..<300 where !flowing.isSet { try await Task.sleep(for: .milliseconds(100)) }
        #expect(flowing.isSet, "no download progress within 30 s")
        let cancelledAt = ContinuousClock.now
        download.cancel()
        await #expect(throws: CancellationError.self) { try await download.value }
        #expect(ContinuousClock.now - cancelledAt < .seconds(5), "cancel must stop the transfer, not wait for it")
        #expect(!FileManager.default.fileExists(atPath: store.appending(path: "openai_whisper-small").path))
    }
}

private final class Fractions: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Double] = []
    var values: [Double] { lock.withLock { storage } }
    func append(_ value: Double) { lock.withLock { storage.append(value) } }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
