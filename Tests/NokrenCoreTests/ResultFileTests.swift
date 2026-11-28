import Foundation
import Testing
@testable import NokrenCore

/// Result capabilities, missing and moved outputs, multi-file results and job relationships.
/// Files are empty placeholders: kinds come from the file system's type (the extension) and folder layout.
struct ResultFileTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "nokren-result-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    @discardableResult
    func touch(_ name: String) throws -> URL {
        let url = folder.appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        return url
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: folder)
    }

    @Test(.enabled(if: InputClassifier.typeDatabaseAvailable))
    func kindAndOperationsComeFromTheFile() throws {
        defer { cleanUp() }
        let cases: [(String, ResultFile.Kind, [ResultOperation])] = [
            ("a.png", .image, [.convertImage]),
            ("a.mp4", .video, [.extractAudio, .convertVideo, .transcribe]),
            ("a.m4a", .audio, [.extractAudio, .transcribe]),
            ("a.pdf", .pdf, [.convertToMarkdown]),
            ("a.srt", .text, []),
            ("a.md", .text, []),
            ("a.txt", .text, []),
        ]
        for (name, kind, operations) in cases {
            let file = ResultFile.inspect(try touch(name))
            #expect(file.availability == .available, "\(name)")
            #expect(file.kind == kind, "\(name)")
            #expect(ResultOperation.available(for: file.kind) == operations, "\(name)")
        }
    }

    @Test func aPDFSavedUnderAnUnknownExtensionIsStillAPDF() throws {
        defer { cleanUp() }
        // What yt-dlp leaves for a direct PDF link.
        let url = folder.appending(path: "1706 [1706].unknown_video")
        try Data("%PDF-1.5\n".utf8).write(to: url)
        #expect(ResultFile.inspect(url).kind == .pdf)
        #expect(ResultFile.inspect(try touch("notes.unknown_video")).kind == .other)
    }

    @Test func agentReadyFolderIsAPackageAndOtherFoldersAreNot() throws {
        defer { cleanUp() }
        try touch("Doc Markdown/document.md")
        try touch("Doc Markdown/manifest.json")
        try touch("Plain/readme.txt")
        let package = ResultFile.inspect(folder.appending(path: "Doc Markdown"))
        #expect(package.kind == .documentPackage)
        #expect(ResultOperation.available(for: package.kind).isEmpty, "no engine takes a package as input")
        #expect(ResultFile.inspect(folder.appending(path: "Plain")).kind == .folder)
    }

    @Test(.enabled(if: InputClassifier.typeDatabaseAvailable))
    func deletedOutputIsMissingButKeepsAGuessedKind() throws {
        defer { cleanUp() }
        let url = try touch("gone.mp4")
        try FileManager.default.removeItem(at: url)
        let file = ResultFile.inspect(url)
        #expect(file.availability == .missing)
        #expect(!file.isUsable)
        #expect(file.kind == .video)
        #expect(ResultOperation.transcribe.inputs(from: [file]).isEmpty, "a missing file is never offered as input")
    }

    @Test func renamedOutputIsFoundThroughItsBookmark() throws {
        defer { cleanUp() }
        let url = try touch("clip.mp4")
        let bookmark = try #require(ResultFile.bookmark(for: url))
        let renamed = folder.appending(path: "sub/renamed clip.mp4")
        try FileManager.default.createDirectory(at: renamed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: renamed)

        let file = ResultFile.inspect(url, bookmark: bookmark)
        #expect(file.availability == .moved)
        #expect(file.isUsable)
        #expect(file.recorded == url)
        #expect(file.url.resolvingSymlinksInPath().path == renamed.resolvingSymlinksInPath().path)

        try FileManager.default.removeItem(at: renamed)
        #expect(ResultFile.inspect(url, bookmark: bookmark).availability == .missing)
    }

    @Test func trashedFilesCountAsDeleted() {
        #expect(ResultFile.isInTrash(URL(filePath: "/Users/someone/.Trash/clip.mp4")))
        #expect(ResultFile.isInTrash(URL(filePath: "/Volumes/Drive/.Trashes/501/clip.mp4")))
        #expect(!ResultFile.isInTrash(URL(filePath: "/Users/someone/Movies/clip.mp4")))
    }

    @Test func outputOnAnUnmountedVolume() {
        let name = "NokrenNotMounted-\(UUID().uuidString)"
        let file = ResultFile.inspect(URL(filePath: "/Volumes/\(name)/Movies/clip.mp4"))
        #expect(file.availability == .volumeUnavailable(name))
        #expect(!file.isUsable)
    }

    @Test func unreadableOutput() throws {
        defer { cleanUp() }
        let locked = folder.appending(path: "locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let url = locked.appending(path: "a.png")
        try Data("x".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(ResultFile.inspect(url).availability == .noPermission)
    }

    @Test(.enabled(if: InputClassifier.typeDatabaseAvailable))
    func symlinksAreJudgedByTheirTarget() throws {
        defer { cleanUp() }
        let target = try touch("real.png")
        let link = folder.appending(path: "link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let file = ResultFile.inspect(link)
        #expect(file.availability == .available)
        #expect(file.kind == .image)

        try FileManager.default.removeItem(at: target)
        #expect(ResultFile.inspect(link).availability == .missing, "a dangling link is missing")
    }

    @Test(.enabled(if: InputClassifier.typeDatabaseAvailable))
    func batchInputsTakeOnlyCompatibleUsableFiles() throws {
        defer { cleanUp() }
        let image = try touch("a.png")
        let video = try touch("b.mp4")
        let audio = try touch("c.m4a")
        let missing = folder.appending(path: "d.mp4")
        let transcript = try touch("b.srt")
        // Several outputs of one job (a transcription) next to outputs of other jobs.
        let files = [image, video, audio, missing, transcript, video].map { ResultFile.inspect($0) }

        #expect(ResultOperation.transcribe.inputs(from: files) == [video, audio], "deduplicated, missing and text skipped")
        #expect(ResultOperation.convertVideo.inputs(from: files) == [video])
        #expect(ResultOperation.convertImage.inputs(from: files) == [image])
        #expect(ResultOperation.convertToMarkdown.inputs(from: files).isEmpty)
    }

    @Test @MainActor func originIsRecordedAndSurvivesReload() async throws {
        defer { cleanUp() }
        let output = try touch("out.webp")
        let file = folder.appending(path: "history.json")
        let history = HistoryStore(fileURL: file)
        let queue = JobQueue(runner: { _, _ in JobOutcome(outputs: [output]) })
        queue.onFinish = history.record
        let spec = JobSpec.convertImage(ImageConversionRequest(source: output, destinationDirectory: folder, options: .init()))
        let first = queue.enqueue(spec)
        let second = queue.enqueue(spec, origin: first.id)
        await queue.waitUntilIdle()

        #expect(first.origin == nil)
        #expect(second.origin == first.id)
        let reloaded = HistoryStore(fileURL: file)
        let entry = try #require(reloaded.entries.first { $0.id == second.id })
        #expect(entry.origin == first.id)
        #expect(entry.bookmarks?.count == 1, "one bookmark per output")
    }

    @Test @MainActor func historyWrittenBeforeRelationshipsStillLoads() throws {
        defer { cleanUp() }
        let file = folder.appending(path: "history.json")
        // An entry as the previous release wrote it: no origin, no bookmarks.
        let spec = JobSpec.convertImage(ImageConversionRequest(source: URL(filePath: "/tmp/a.png"), destinationDirectory: URL(filePath: "/tmp/"), options: .init()))
        let old: [String: Any] = [
            "id": "2B1C6A2E-7C1F-4C55-9B0E-2D7A0C7E9E11", "kind": "image", "title": "a.png", "finishedAt": 786_000_000,
            "outputs": ["file:///tmp/a.webp"], "outputBytes": 10,
            "spec": try JSONSerialization.jsonObject(with: JSONEncoder().encode(spec)),
        ]
        try JSONSerialization.data(withJSONObject: [old]).write(to: file)

        let history = HistoryStore(fileURL: file)
        let entry = try #require(history.entries.first)
        #expect(entry.origin == nil)
        #expect(entry.bookmarks == nil)
        #expect(entry.outputs == [URL(string: "file:///tmp/a.webp")!])
    }
}
