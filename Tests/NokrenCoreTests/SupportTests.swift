import Foundation
import Testing
@testable import NokrenCore

struct InputClassifierTests {
    @Test func foldersOpenWithTheirSubfolders() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "nokren-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["a10.jpg", "a2.jpg", "trip/day 1/b.heic", ".hidden/c.jpg", "Photos.photoslibrary/originals/d.jpg"] {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        try FileManager.default.createSymbolicLink(at: root.appending(path: "trip/loop"), withDestinationURL: root)
        func names(_ url: URL, limit: Int = 10_000) -> [String] { InputClassifier.files(at: url, limit: limit).map(\.lastPathComponent) }

        #expect(names(root) == ["a2.jpg", "a10.jpg", "Photos.photoslibrary", "b.heic", "loop"])
        #expect(names(root.appending(path: "a2.jpg")) == ["a2.jpg"])
        #expect(names(root.appending(path: "Photos.photoslibrary")) == ["Photos.photoslibrary"])
        // The dropped folder itself is always read whole.
        #expect(names(root, limit: 1) == ["a2.jpg", "a10.jpg", "Photos.photoslibrary"])
    }

    @Test func extractsLinksFromMessyPaste() {
        let text = """
        look: <https://youtu.be/abc> and https://vimeo.com/1, again https://youtu.be/abc
        ftp://nope.example file:///etc/hosts javascript:alert(1) http://localhost
        """
        #expect(InputClassifier.links(in: text).map(\.absoluteString) == ["https://youtu.be/abc", "https://vimeo.com/1"])
    }

    @Test func acceptsAddressesWithoutSchemeOnlyWhenUnambiguous() {
        let text = """
        youtube.com/watch?v=jNQXAC9IVRw www.example.org vimeo.com/1#t=5
        README.md notes.txt me@mail.com/x e.g./x localhost:8080/x 1.2/3 example.com:8080/x bad..com/x a\\b.com/x
        """
        let (links, skipped) = InputClassifier.scan(text)
        #expect(links.map(\.absoluteString) == ["https://youtube.com/watch?v=jNQXAC9IVRw", "https://www.example.org", "https://vimeo.com/1#t=5"])
        #expect(skipped == ["README.md", "notes.txt", "me@mail.com/x", "e.g./x", "localhost:8080/x", "1.2/3", "example.com:8080/x",
                            "bad..com/x", "a\\b.com/x"])
    }

    /// The same video pasted twice, once with a share tracker, downloads once; a different start time is a different link.
    @Test func aLinkRepeatedWithOnlyTrackingChangedCountsOnce() {
        let text = "https://youtu.be/abc https://youtu.be/abc?si=XyZ youtu.be/abc http://WWW.youtu.be/abc https://youtu.be/abc?t=30"
        #expect(InputClassifier.scan(text).links.map(\.absoluteString) == ["https://youtu.be/abc", "https://youtu.be/abc?t=30"])
        #expect(InputClassifier.scan(text).skipped.isEmpty)
    }

    @Test func classifiesByType() {
        #expect(InputClassifier.kind(of: URL(filePath: "/x/a.HEIC")) == .image)
        #expect(InputClassifier.kind(of: URL(filePath: "/x/a.mov")) == .video)
        #expect(InputClassifier.kind(of: URL(filePath: "/x/a.flac")) == .audio)
        #expect(InputClassifier.kind(of: URL(filePath: "/x/a.zip")) == .other)
        #expect(InputClassifier.kind(of: URL(filePath: "/x/Report.PDF")) == .document)
    }
}

struct ProcessRunnerTests {
    @Test func streamsStdoutAndCollectsStderr() async throws {
        let lines = LineCollector()
        let result = try await ProcessRunner.run(
            URL(filePath: "/bin/sh"),
            arguments: ["-c", "printf 'one\\ntwo\\n'; echo oops >&2; exit 3"],
            onStdout: { lines.append($0) }
        )
        #expect(lines.lines == ["one", "two"])
        #expect(result.exitCode == 3)
        #expect(result.stderrTail == ["oops"])
    }

    @Test func argumentsAreNotInterpretedByAShell() async throws {
        let lines = LineCollector()
        _ = try await ProcessRunner.run(URL(filePath: "/bin/echo"), arguments: ["$(whoami); rm -rf /"], onStdout: { lines.append($0) })
        #expect(lines.lines == ["$(whoami); rm -rf /"])
    }

    @Test func cancellationStopsTheProcessPromptly() async throws {
        let started = ContinuousClock.now
        let task = Task {
            try await ProcessRunner.run(URL(filePath: "/bin/sleep"), arguments: ["30"])
        }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    @Test func concurrentProcessDoesNotHoldAnotherJobsPipesOpen() async throws {
        let started = ContinuousClock.now
        let short = Task { try await ProcessRunner.run(URL(filePath: "/bin/sh"), arguments: ["-c", "sleep 0.5; echo done"]) }
        try await Task.sleep(for: .milliseconds(100))
        let long = Task { try await ProcessRunner.run(URL(filePath: "/bin/sleep"), arguments: ["4"]) }
        _ = try await short.value
        #expect(ContinuousClock.now - started < .seconds(2), "short job must not wait for the unrelated long one")
        long.cancel()
    }

    @Test func processTreeIgnoringSIGINTIsKilledAfterGracePeriod() async throws {
        // The grandchild inherits the ignored SIGINT and holds stdout open, like yt-dlp's Python child would.
        let task = Task {
            try await ProcessRunner.run(URL(filePath: "/bin/sh"), arguments: ["-c", "trap '' INT; /bin/sleep 60 & wait"])
        }
        try await Task.sleep(for: .milliseconds(300))
        let started = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - started < .seconds(8))
    }
}

/// A suite on disk outlives the test: removePersistentDomain empties it but leaves the plist in ~/Library/Preferences.
final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values[key] = nil }
}

struct SettingsTests {
    @Test @MainActor func settingsSurviveReload() throws {
        let defaults = MemoryDefaults()
        let store = SettingsStore(defaults: defaults)
        store.settings.image.format = .avif
        store.settings.download.mode = .audio
        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.settings.image.format == .avif)
        #expect(reloaded.settings.download.mode == .audio)
    }

    @Test @MainActor func settingsSavedBeforeTranscriptionStillLoad() throws {
        let defaults = MemoryDefaults()
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(NokrenSettings())) as! [String: Any]
        old.removeValue(forKey: "transcription")
        old["downloadFolder"] = URL(filePath: "/tmp/nokren-old-downloads").absoluteString
        defaults.set(try JSONSerialization.data(withJSONObject: old), forKey: SettingsStore.key)
        let store = SettingsStore(defaults: defaults)
        #expect(store.settings.downloadFolder.path == "/tmp/nokren-old-downloads")
        #expect(store.settings.transcription == TranscriptionOptions())
    }

    /// Every saved settings blob says Whole Playlist `true` from the old default; it is now chosen per download.
    @Test @MainActor func savedWholePlaylistIsNotRestored() throws {
        let defaults = MemoryDefaults()
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(NokrenSettings())) as! [String: Any]
        var download = old["download"] as! [String: Any]
        download["allowPlaylist"] = true
        download["subtitles"] = true
        old["download"] = download
        defaults.set(try JSONSerialization.data(withJSONObject: old), forKey: SettingsStore.key)
        let store = SettingsStore(defaults: defaults)
        #expect(!store.settings.download.allowPlaylist)
        #expect(store.settings.download.subtitles, "the other download options are kept")
        #expect(!NokrenSettings().download.allowPlaylist)
    }

    /// Prefer MP4 was saved as the old default `false`; such settings get the new default once, later choices stay.
    @Test @MainActor func preferMP4BecomesTheDefaultOnceForOldSettings() throws {
        let defaults = MemoryDefaults()
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(NokrenSettings())) as! [String: Any]
        old.removeValue(forKey: "defaultsRevision")
        var download = old["download"] as! [String: Any]
        download["preferCompatible"] = false
        old["download"] = download
        defaults.set(try JSONSerialization.data(withJSONObject: old), forKey: SettingsStore.key)
        let store = SettingsStore(defaults: defaults)
        #expect(store.settings.download.preferCompatible)
        #expect(NokrenSettings().download.preferCompatible)

        store.settings.download.preferCompatible = false
        #expect(!SettingsStore(defaults: defaults).settings.download.preferCompatible, "a choice made after the change is kept")
    }

    @Test @MainActor func historyPersistsFinishedJobs() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "nokren-history-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let history = HistoryStore(fileURL: file)
        let queue = JobQueue(runner: { _, _ in JobOutcome(outputs: [URL(filePath: "/tmp/out.webp")], outputBytes: 10) })
        queue.onFinish = history.record
        let job = queue.enqueue(.convertImage(ImageConversionRequest(source: URL(filePath: "/tmp/in.png"), destinationDirectory: URL(filePath: "/tmp"), options: .init())))
        await queue.waitUntilIdle()
        #expect(job.state.isFinished)
        let reloaded = HistoryStore(fileURL: file)
        #expect(reloaded.entries.first?.outputs == [URL(filePath: "/tmp/out.webp")])
        #expect(reloaded.entries.first?.kind == .image)
    }
}
