import Foundation
import Testing
@testable import NokrenCore

struct YTDLPTests {
    let tools = Toolchain(ytdlp: URL(filePath: "/bin/yt-dlp"), ffmpeg: URL(filePath: "/opt/homebrew/bin/ffmpeg"), jsRuntime: nil)
    let destination = URL(filePath: "/tmp/out", directoryHint: .isDirectory)

    func request(_ url: String = "https://example.com/v", configure: (inout DownloadOptions) -> Void = { _ in }) -> DownloadRequest {
        var options = DownloadOptions()
        configure(&options)
        return DownloadRequest(url: URL(string: url)!, destination: destination, options: options)
    }

    @Test func urlIsLastAndAfterDoubleDash() throws {
        let args = try YTDLP.arguments(for: request("https://example.com/-rf"), toolchain: tools)
        #expect(Array(args.suffix(2)) == ["--", "https://example.com/-rf"])
        #expect(args.contains("--ignore-config"))
        #expect(args.contains("/opt/homebrew/bin/ffmpeg"))
    }

    @Test func rejectsNonHTTPAndEscapingTemplates() {
        #expect(throws: DownloadError.self) { try YTDLP.arguments(for: request("file:///etc/passwd"), toolchain: tools) }
        for template in ["/abs/%(title)s.%(ext)s", "../%(title)s.%(ext)s", "a/../../b.%(ext)s", "~/x.%(ext)s"] {
            #expect(throws: DownloadError.self) {
                try YTDLP.arguments(for: request { $0.filenameTemplate = template }, toolchain: tools)
            }
        }
        #expect(throws: Never.self) {
            try YTDLP.arguments(for: request { $0.filenameTemplate = "%(uploader)s/%(title)s.%(ext)s" }, toolchain: tools)
        }
    }

    @Test func offeredFileNamesAreValidAndKeepPlaylistItemsApart() throws {
        for naming in FileNaming.allCases {
            let args = try YTDLP.arguments(for: request { $0.filenameTemplate = naming.template }, toolchain: tools)
            #expect(args.contains(naming.template))
            #expect(naming.template.contains("%(id)s") || naming.template.contains("playlist_index"))
        }
    }

    @Test func subtitleLanguagesToggleAndKeepOne() {
        var languages = SubtitleLanguages("en.*, ru")
        #expect(languages.codes == ["en", "ru"])
        languages.toggle("ru")
        languages.toggle("de")
        #expect(languages.text == "en.*,de.*")
        languages.toggle("en")
        languages.toggle("de")
        #expect(languages.text == "de.*")
    }

    @Test(arguments: ["all,-live_chat", "zh-Hans", "en.*,all"]) func subtitleCodesOutsideTheMenuAreCustom(text: String) {
        #expect(SubtitleLanguages(text).codes == nil)
    }

    @Test func audioOriginalDoesNotReencode() throws {
        let args = try YTDLP.arguments(for: request { $0.mode = .audio }, toolchain: tools)
        #expect(args.contains("--extract-audio"))
        #expect(!args.contains("--audio-format"))
        let mp3 = try YTDLP.arguments(for: request { $0.mode = .audio; $0.audioFormat = .mp3 }, toolchain: tools)
        #expect(mp3.contains("--audio-format") && mp3.contains("mp3"))
    }

    @Test func videoSortCombinesHeightAndCompatibility() throws {
        let args = try YTDLP.arguments(for: request { $0.maxHeight = 1080; $0.preferCompatible = true }, toolchain: tools)
        let index = try #require(args.firstIndex(of: "--format-sort"))
        #expect(args[index + 1] == "res:1080,vcodec:h264,acodec:aac")
        #expect(args.contains("--merge-output-format"))
        let plain = try YTDLP.arguments(for: request { $0.preferCompatible = false }, toolchain: tools)
        #expect(!plain.contains("--format-sort") && !plain.contains("--merge-output-format"))
    }

    /// The default download is H.264/AAC in MP4, picked from the site's streams, never re-encoded.
    @Test func defaultVideoIsQuickTimeCompatibleWithoutReencoding() throws {
        let args = try YTDLP.arguments(for: request(), toolchain: tools)
        let sort = try #require(args.firstIndex(of: "--format-sort"))
        #expect(args[sort + 1] == "vcodec:h264,acodec:aac")
        let merge = try #require(args.firstIndex(of: "--merge-output-format"))
        #expect(args[merge + 1] == "mp4")
        #expect(!args.contains("--recode-video") && !args.contains("--remux-video"))
        #expect(args.contains("before_dl:NOKREN_CODEC %(vcodec)s"))
    }

    @Test func compatibilityNoteOnlyWhenNoH264OrHEVCArrived() {
        #expect(YTDLP.compatibilityNote(videoCodecs: ["avc1.640028"]) == nil)
        #expect(YTDLP.compatibilityNote(videoCodecs: ["hvc1.1.6.L120.90"]) == nil)
        #expect(YTDLP.compatibilityNote(videoCodecs: ["NA", "none"]) == nil, "unknown codec or audio only: nothing to claim")
        #expect(YTDLP.compatibilityNote(videoCodecs: []) == nil)
        let note = YTDLP.compatibilityNote(videoCodecs: ["vp09.00.51.08", "avc1.4d401f", "av01.0.12M.08", "vp9"])
        #expect(note?.contains("VP9, AV1") == true && note?.contains("QuickTime") == true)
        #expect(YTDLP.parse("NOKREN_CODEC av01.0.08M.08") == .videoCodec("av01.0.08M.08"))
    }

    /// A `watch?v=…&list=…` link is what the address bar holds while watching from a playlist.
    @Test func defaultsDownloadOnlyTheLinkedVideo() throws {
        let link = "https://www.youtube.com/watch?v=Q1fMMYyt0I4&list=PLav47HAVZMjkxzzLDqYpTCosbsWjosUN0"
        let args = try YTDLP.arguments(for: request(link), toolchain: tools)
        #expect(args.contains("--no-playlist") && !args.contains("--yes-playlist"))
        let opted = try YTDLP.arguments(for: request(link) { $0.allowPlaylist = true }, toolchain: tools)
        #expect(opted.contains("--yes-playlist") && !opted.contains("--no-playlist"))
    }

    @Test func itemCapLimitsPlaylistsBeforeTheURL() throws {
        let args = try YTDLP.arguments(for: request { $0.maxItems = 1 }, toolchain: tools)
        let index = try #require(args.firstIndex(of: "--playlist-items"))
        #expect(args[index + 1] == "1:1")
        #expect(index < args.lastIndex(of: "--")!)
        #expect(!(try YTDLP.arguments(for: request(), toolchain: tools)).contains("--playlist-items"))
    }

    @Test func parsesRealOutputLines() {
        #expect(YTDLP.parse("NOKREN_ITEM 397+251|NA|NA|Me at the zoo | part 1") == .item(title: "Me at the zoo | part 1", streams: 2, index: nil, count: nil))
        #expect(YTDLP.parse("NOKREN_PROGRESS 1024|223779|NA|NA|NA|NA|NA|downloading") == .progress(done: 1024, total: 223779, speed: nil, eta: nil, finished: false))
        #expect(YTDLP.parse("NOKREN_PROGRESS 10|NA|500.5|2.5|3|NA|NA|downloading") == .progress(done: 10, total: 500, speed: 2.5, eta: 3, finished: false))
        // Fragmented (HLS) downloads: no byte total, use fragments.
        #expect(YTDLP.parse("NOKREN_PROGRESS 999|NA|NA|NA|NA|3|10|downloading") == .progress(done: 3, total: 10, speed: nil, eta: nil, finished: false))
        #expect(YTDLP.parse("NOKREN_FILE /tmp/a b.mp4") == .file(URL(filePath: "/tmp/a b.mp4")))
        #expect(YTDLP.parse("[youtube] Extracting URL") == nil)
        #expect(YTDLP.parse("NOKREN_PROGRESS garbage") == nil)
    }

    @Test func trackerFoldsStreamsAndPlaylistItems() throws {
        var tracker = DownloadProgressTracker()
        tracker.consume(.item(title: "A", streams: 2, index: 2, count: 4))
        tracker.consume(.progress(done: 50, total: 100, speed: nil, eta: nil, finished: false))
        // item 2 of 4, first of two streams half done: (1 + 0.25) / 4
        #expect(abs(try #require(tracker.progress.fraction) - 0.3125) < 1e-9)
        tracker.consume(.progress(done: 100, total: 100, speed: nil, eta: nil, finished: true))
        tracker.consume(.progress(done: 100, total: 100, speed: nil, eta: nil, finished: true))
        #expect(tracker.progress.fraction == 0.5)
        #expect(tracker.progress.phase == "Processing")
    }

    @Test func humanErrorsPreferSpecificCauses() {
        #expect(YTDLP.humanError(from: ["ERROR: [generic] x: Unable to download webpage: HTTP Error 404: Not Found"]) == "Nothing was found at this link (HTTP 404).")
        #expect(YTDLP.humanError(from: ["ERROR: Unsupported URL: https://x.y"]) == "This site isn't supported by yt-dlp.")
        // "page" contains "age"; must not be read as age restriction.
        #expect(!YTDLP.humanError(from: ["ERROR: something odd on the page"]).contains("age-restricted"))
        #expect(YTDLP.humanError(from: ["WARNING: a", "ERROR: brand new failure"]) == "brand new failure")
        #expect(YTDLP.humanError(from: []) == "yt-dlp stopped with an unknown error.")
    }

    @Test func checksumLookupMatchesExactAssetName() {
        let sums = """
        1111  yt-dlp_macos.zip
        ABCD  yt-dlp_macos
        2222  yt-dlp_macos_legacy
        """
        #expect(YTDLPInstaller.expectedChecksum(in: sums, asset: "yt-dlp_macos") == "abcd")
        #expect(YTDLPInstaller.expectedChecksum(in: sums, asset: "yt-dlp") == nil)
    }
}

struct DownloadPublishTests {
    @Test func movesFilesWithoutOverwritingAndKeepsSubfolders() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "nokren-publish-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appending(path: "staging")
        let destination = root.appending(path: "dest")
        try FileManager.default.createDirectory(at: staging.appending(path: "Channel"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("existing".utf8).write(to: destination.appending(path: "clip.webm"))
        try Data("new".utf8).write(to: staging.appending(path: "clip.webm"))
        try Data("sub".utf8).write(to: staging.appending(path: "Channel/clip.en.vtt"))
        try Data("partial".utf8).write(to: staging.appending(path: "other.webm.part"))

        let moved = try Downloader.publish(staging: staging, into: destination)

        #expect(try String(contentsOf: destination.appending(path: "clip.webm"), encoding: .utf8) == "existing")
        #expect(try String(contentsOf: destination.appending(path: "clip 2.webm"), encoding: .utf8) == "new")
        #expect(moved["clip.webm"]?.lastPathComponent == "clip 2.webm")
        #expect(FileManager.default.fileExists(atPath: destination.appending(path: "Channel/clip.en.vtt").path))
        #expect(!FileManager.default.fileExists(atPath: destination.appending(path: "other.webm.part").path))
    }

    /// A collision renumbers a video and its subtitles together; a taken name anywhere in the group moves all of
    /// them on, and nothing already there is replaced.
    @Test func subtitlesKeepTheirVideosNameThroughCollisions() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "nokren-publish-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appending(path: "dest")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        func download(_ attempt: Int) throws -> [String: URL] {
            let staging = root.appending(path: "staging\(attempt)")
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            for name in ["Clip [id].mp4", "Clip [id].en.vtt", "Clip [id].ru.vtt"] {
                try Data("\(name) #\(attempt)".utf8).write(to: staging.appending(path: name))
            }
            return try Downloader.publish(staging: staging, into: destination)
        }
        func text(_ name: String) throws -> String { try String(contentsOf: destination.appending(path: name), encoding: .utf8) }

        _ = try download(1)
        // Only a subtitle of the next number is taken, by an unrelated file: the whole second download skips to 3.
        try Data("unrelated".utf8).write(to: destination.appending(path: "Clip [id] 2.ru.vtt"))
        let second = try download(2)
        let third = try download(3)

        #expect(try text("Clip [id].mp4") == "Clip [id].mp4 #1")
        #expect(try text("Clip [id].en.vtt") == "Clip [id].en.vtt #1")
        #expect(try text("Clip [id] 2.ru.vtt") == "unrelated")
        #expect(!FileManager.default.fileExists(atPath: destination.appending(path: "Clip [id] 2.mp4").path))
        #expect(!FileManager.default.fileExists(atPath: destination.appending(path: "Clip [id] 2.en.vtt").path))
        #expect(second["Clip [id].mp4"]?.lastPathComponent == "Clip [id] 3.mp4")
        #expect(second["Clip [id].en.vtt"]?.lastPathComponent == "Clip [id] 3.en.vtt")
        #expect(try text("Clip [id] 3.ru.vtt") == "Clip [id].ru.vtt #2")
        #expect(third.values.map(\.lastPathComponent).sorted() == ["Clip [id] 4.en.vtt", "Clip [id] 4.mp4", "Clip [id] 4.ru.vtt"])
        let names = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        #expect(names.count == 10, "3 downloads × 3 files + the unrelated one, no temporary folder left: \(names)")
    }
}

/// A fake yt-dlp (shell script) lets us test Downloader's process handling without the network.
struct FakeYTDLPTests {
    func makeTool(_ script: String, in root: URL) throws -> Toolchain {
        let tool = root.appending(path: "yt-dlp")
        try ("#!/bin/sh\n" + script).write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        return Toolchain(ytdlp: tool, ffmpeg: nil, jsRuntime: nil)
    }

    @Test func partialPlaylistFailureStillDeliversFinishedItems() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "nokren-fake-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // cwd is the staging folder; one item finishes, the next one is private.
        let tools = try makeTool("""
        echo "NOKREN_ITEM 18|1|2|First"
        echo video > "$PWD/First.mp4"
        echo "NOKREN_FILE $PWD/First.mp4"
        echo "ERROR: [youtube] xyz: Private video. Sign in if you've been granted access" >&2
        exit 1
        """, in: root)
        let request = DownloadRequest(url: URL(string: "https://example.com/playlist")!, destination: root.appending(path: "dest"))
        let outcome = try await Downloader(toolchain: tools, stagingRoot: root.appending(path: "staging")).run(request) { _ in }
        #expect(outcome.outputs.map(\.lastPathComponent) == ["First.mp4"])
        #expect(outcome.notes.first == "Some items failed: This video is private.")
        // Only the (empty) lock file may remain; the staging folder itself is gone.
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "staging").path).allSatisfy { $0.hasSuffix(".lock") })
    }

    @Test func totalFailureThrowsHumanError() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "nokren-fake-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let tools = try makeTool("echo 'ERROR: Unsupported URL: https://example.com/x' >&2; exit 1", in: root)
        let request = DownloadRequest(url: URL(string: "https://example.com/x")!, destination: root.appending(path: "dest"))
        await #expect(throws: DownloadError.failed(message: "This site isn't supported by yt-dlp.", log: ["ERROR: Unsupported URL: https://example.com/x"])) {
            try await Downloader(toolchain: tools, stagingRoot: root.appending(path: "staging")).run(request) { _ in }
        }
    }

    @Test func sameRequestRunningTwiceGetsSeparateStaging() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "nokren-lease-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var first: StagingLease? = try StagingLease.acquire("abc", in: root)
        let second = try StagingLease.acquire("abc", in: root)
        #expect(first?.name == "abc")
        #expect(second.name != "abc")
        first = nil
        #expect(try StagingLease.acquire("abc", in: root).name == "abc", "released when the holder goes away")
    }
}
