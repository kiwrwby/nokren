import Foundation
import Testing
@testable import NokrenCore

/// `OutputFile.place` across volumes, onto small disk images made for each test: a source is removed only after a whole
/// copy got the result's name, and a failed or partial copy leaves the source as it was and no result behind.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct FileMoveTests {
    /// A disk image attached under the test's own folder, detached and deleted when the test ends.
    private final class Volume {
        let base: URL
        let root: URL

        init(_ fileSystem: String, megabytes: Int) throws {
            base = FileManager.default.temporaryDirectory.appending(path: "nokren-volume-\(UUID().uuidString)", directoryHint: .isDirectory)
            root = base.appending(path: "mount", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let image = base.appending(path: "volume.dmg").path
            try Self.hdiutil(["create", "-quiet", "-size", "\(megabytes)m", "-fs", fileSystem, "-volname", "NokrenTest", image])
            try Self.hdiutil(["attach", "-quiet", "-nobrowse", "-mountpoint", root.path, image])
        }

        deinit {
            try? Self.hdiutil(["detach", "-quiet", "-force", root.path])
            try? FileManager.default.removeItem(at: base)
        }

        /// What a test can have put there; the file system's own entries (`.fseventsd`, `.Trashes`) aren't counted.
        var contents: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { !$0.hasPrefix(".") || $0.hasPrefix(".nokren-") }.sorted()
        }

        private static func hdiutil(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/hdiutil")
            process.arguments = arguments
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    private final class Sources {
        let root = FileManager.default.temporaryDirectory.appending(path: "nokren-move-\(UUID().uuidString)", directoryHint: .isDirectory)

        init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }

        deinit {
            chmod(root.path, 0o700)
            if let names = FileManager.default.subpaths(atPath: root.path) { for name in names { chmod(root.appending(path: name).path, 0o700) } }
            try? FileManager.default.removeItem(at: root)
        }

        func file(_ path: String, megabytes: Int = 0, text: String = "") throws -> URL {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = Data(text.utf8)
            if megabytes > 0 {
                data = Data(count: megabytes << 20)
                data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
            }
            try data.write(to: url)
            return url
        }
    }

    private func digest(_ url: URL) throws -> Data { try Data(contentsOf: url) }

    @Test(arguments: ["APFS", "ExFAT"])
    func aFullVolumeFailsTheMoveAndKeepsTheSource(_ fileSystem: String) throws {
        let volume = try Volume(fileSystem, megabytes: 8)
        let sources = try Sources()
        let big = try sources.file("big.bin", megabytes: 20)
        let original = try digest(big)
        #expect(throws: (any Error).self) { try OutputFile.place(big, directory: volume.root) }
        #expect(try digest(big) == original)
        #expect(volume.contents.isEmpty)

        let album = sources.root.appending(path: "Album", directoryHint: .isDirectory)
        for index in 1...4 { _ = try sources.file("Album/\(index).bin", megabytes: 3) }
        #expect(throws: (any Error).self) { try OutputFile.place(album, directory: volume.root) }
        #expect(FileCopy.tally(album.path) == FileCopy.Tally(entries: 5, bytes: 12 << 20))
        #expect(volume.contents.isEmpty)
    }

    @Test func aFolderWithAnUnreadableFileIsNotMoved() throws {
        let volume = try Volume("APFS", megabytes: 20)
        let sources = try Sources()
        let locked = try sources.file("Album/locked.png", text: "locked")
        _ = try sources.file("Album/open.png", text: "open")
        #expect(chmod(locked.path, 0) == 0)
        #expect(throws: (any Error).self) { try OutputFile.place(locked.deletingLastPathComponent(), directory: volume.root) }
        #expect(throws: (any Error).self) { try OutputFile.place(locked, directory: volume.root) }
        #expect(FileManager.default.fileExists(atPath: locked.path))
        #expect(FileManager.default.fileExists(atPath: sources.root.appending(path: "Album/open.png").path))
        #expect(volume.contents.isEmpty)
    }

    @Test func aCancelledMoveKeepsTheSource() async throws {
        let volume = try Volume("APFS", megabytes: 600)
        let sources = try Sources()
        let big = try sources.file("big.bin", megabytes: 400)
        let destination = volume.root
        let move = Task.detached { try OutputFile.place(big, directory: destination) }
        try await Task.sleep(for: .milliseconds(40))
        move.cancel()
        await #expect(throws: CancellationError.self) { try await move.value }
        #expect(FileCopy.tally(big.path)?.bytes == 400 << 20)
        #expect(volume.contents.isEmpty)
    }

    @Test func aResultThatCantTakeItsNameKeepsTheSource() async throws {
        let volume = try Volume("APFS", megabytes: 300)
        let sources = try Sources()
        let big = try sources.file("big.bin", megabytes: 100)
        let destination = volume.root
        // The destination turns read-only while the copy is written, so the final rename out of the temporary folder fails.
        let watcher = Task.detached { () async -> String? in
            while !Task.isCancelled {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: destination.path)) ?? []
                if let folder = names.first(where: { $0.hasPrefix(".nokren-") }),
                   FileManager.default.fileExists(atPath: destination.appending(path: folder).appending(path: "copy").path) {
                    chmod(destination.path, 0o555)
                    return Optional(folder)
                }
                try? await Task.sleep(for: .milliseconds(1))
            }
            return nil
        }
        #expect(throws: (any Error).self) { try OutputFile.place(big, directory: destination) }
        let folder = await watcher.value
        chmod(destination.path, 0o755)
        #expect(folder != nil)
        #expect(FileCopy.tally(big.path)?.bytes == 100 << 20)
        #expect(!volume.contents.contains("big.bin"))
        if let folder {
            // The folder couldn't be removed from the read-only destination; its record waits for `recover`.
            try? FileManager.default.removeItem(at: TemporaryFolder.registry.appending(path: "\(folder.dropFirst(".nokren-".count)).json"))
        }
    }

    @Test(arguments: ["APFS", "ExFAT"])
    func sameNamesAtOnceAllLandAndNothingIsReplaced(_ fileSystem: String) async throws {
        let volume = try Volume(fileSystem, megabytes: 40)
        let sources = try Sources()
        let existing = volume.root.appending(path: "clip.mp4")
        try Data("already there".utf8).write(to: existing)
        let files = try (1...8).map { try sources.file("\($0)/clip.mp4", text: "clip \($0)") }
        let destination = volume.root
        let placed = try await withThrowingTaskGroup(of: (String, URL).self) { group in
            for file in files {
                let text = try String(contentsOf: file, encoding: .utf8)
                group.addTask { (text, try OutputFile.place(file, directory: destination)) }
            }
            return try await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
        #expect(Set(placed.values.map(\.lastPathComponent)).count == 8)
        for (text, url) in placed { #expect(try String(contentsOf: url, encoding: .utf8) == text) }
        #expect(try String(contentsOf: existing, encoding: .utf8) == "already there")
        #expect(files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        #expect(!volume.contents.contains { $0.hasPrefix(".nokren-") })
    }

    @Test func linksAreMovedAsLinksAndHardLinksKeepTheirOtherName() throws {
        let volume = try Volume("APFS", megabytes: 20)
        let sources = try Sources()
        let target = try sources.file("target.txt", text: "target")
        let link = sources.root.appending(path: "link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let placedLink = try OutputFile.place(link, directory: volume.root)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: placedLink.path) == target.path)
        #expect(try String(contentsOf: target, encoding: .utf8) == "target")

        let shared = try sources.file("shared.txt", text: "shared")
        let other = sources.root.appending(path: "other name.txt")
        try FileManager.default.linkItem(at: shared, to: other)
        let placed = try OutputFile.place(shared, directory: volume.root)
        #expect(try String(contentsOf: placed, encoding: .utf8) == "shared")
        #expect(try String(contentsOf: other, encoding: .utf8) == "shared")
    }
}
