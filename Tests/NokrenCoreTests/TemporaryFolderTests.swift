import Foundation
import Testing
@testable import NokrenCore

/// Dropping a `TemporaryFolder` without `remove()` releases its lock and leaves everything else, as a killed process does.
/// scripts/qa/crash-recovery.sh kills real ones.
struct TemporaryFolderTests {
    private let fileManager = FileManager.default
    private let base: URL
    private let registry: URL
    private let output: URL

    init() throws {
        base = fileManager.temporaryDirectory.appending(path: "nokren-recovery-\(UUID().uuidString)", directoryHint: .isDirectory)
        registry = base.appending(path: "registry", directoryHint: .isDirectory)
        output = base.appending(path: "output", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: output, withIntermediateDirectories: true)
    }

    private func records() -> [String] { (try? fileManager.contentsOfDirectory(atPath: registry.path)) ?? [] }
    private func contents() throws -> Set<String> { Set(try fileManager.contentsOfDirectory(atPath: output.path)) }
    private func exists(_ url: URL) -> Bool { (try? fileManager.attributesOfItem(atPath: url.path)) != nil }

    /// A folder whose owner died with a half-written file inside.
    @discardableResult
    private func abandon(_ name: String = "media.mp4") throws -> URL {
        let folder = try TemporaryFolder(in: output, registry: registry)
        try Data("half".utf8).write(to: folder.url.appending(path: name))
        return folder.url
    }

    private func rewriteRecord(_ file: URL? = nil, _ edit: (inout [String: Any]) -> Void) throws {
        let file = try file ?? registry.appending(path: try #require(records().first))
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        edit(&json)
        try JSONSerialization.data(withJSONObject: json).write(to: file)
    }

    @Test func finishedWorkLeavesNothing() throws {
        defer { try? fileManager.removeItem(at: base) }
        let folder = try TemporaryFolder(in: output, registry: registry)
        let file = folder.url.appending(path: "x.txt")
        try Data("done".utf8).write(to: file)
        let result = try OutputFile.commit(file, directory: output, baseName: "x", fileExtension: "txt")
        folder.remove()
        folder.remove()

        #expect(try contents() == ["x.txt"])
        #expect(records().isEmpty)
        #expect(try Data(contentsOf: result) == Data("done".utf8))
    }

    @Test func abandonedFoldersGoAndEverythingElseStays() throws {
        defer { try? fileManager.removeItem(at: base) }
        let dead = try abandon()
        // Same shape, no record: an older version's leftovers, someone's own file, another Mac's folder on a shared disk.
        let lookalikes = [".nokren-\(UUID().uuidString).mp4", ".nokren-\(UUID().uuidString)", "video.mp4"]
        for name in lookalikes { try Data("keep".utf8).write(to: output.appending(path: name)) }
        let live = try TemporaryFolder(in: output, registry: registry)
        try Data("busy".utf8).write(to: live.url.appending(path: "media.mp4"))

        #expect(TemporaryFolder.recover(registry: registry) == .init(removed: 1, kept: 1))
        #expect(!exists(dead))
        #expect(try contents() == Set(lookalikes + [live.url.lastPathComponent]))
        #expect(exists(live.url.appending(path: "media.mp4")))
        #expect(TemporaryFolder.recover(registry: registry) == .init(kept: 1), "repeating changes nothing")
        live.remove()
        #expect(records().isEmpty)
    }

    @Test func crashAfterPublishingKeepsTheResult() throws {
        defer { try? fileManager.removeItem(at: base) }
        do {
            let folder = try TemporaryFolder(in: output, registry: registry)
            let file = folder.url.appending(path: "movie.mp4")
            try Data("done".utf8).write(to: file)
            _ = try OutputFile.commit(file, directory: output, baseName: "movie", fileExtension: "mp4")
        }

        #expect(TemporaryFolder.recover(registry: registry).removed == 1)
        #expect(try contents() == ["movie.mp4"])
    }

    @Test func crashBeforeTheFolderIsIdentified() throws {
        defer { try? fileManager.removeItem(at: base) }
        let empty = try TemporaryFolder(in: output, registry: registry).url
        try rewriteRecord { $0["identity"] = nil }
        #expect(TemporaryFolder.recover(registry: registry) == .init(removed: 1))
        #expect(!exists(empty))

        // Nokren writes the identity before any content, so content here isn't provably its own.
        let full = try abandon()
        try rewriteRecord { $0["identity"] = nil }
        #expect(TemporaryFolder.recover(registry: registry) == .init(unproven: 1))
        #expect(exists(full.appending(path: "media.mp4")))
        #expect(records().isEmpty)
    }

    @Test func crashBeforeTheFolderExistsOrDuringCleanup() throws {
        defer { try? fileManager.removeItem(at: base) }
        let folder = try abandon()
        try fileManager.removeItem(at: folder.appending(path: "media.mp4"))
        #expect(TemporaryFolder.recover(registry: registry) == .init(removed: 1), "cleanup stopped after the contents")

        try fileManager.removeItem(at: try abandon())
        #expect(TemporaryFolder.recover(registry: registry) == .init(unproven: 1), "cleanup stopped before the record")
        #expect(records().isEmpty)
    }

    @Test func substitutedFoldersAreLeftAlone() throws {
        defer { try? fileManager.removeItem(at: base) }
        let precious = base.appending(path: "Documents", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: precious, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: precious.appending(path: "thesis.txt"))

        let linked = try abandon()
        try fileManager.removeItem(at: linked)
        try fileManager.createSymbolicLink(at: linked, withDestinationURL: precious)
        #expect(TemporaryFolder.recover(registry: registry) == .init(unproven: 1))
        #expect(exists(linked))

        let replaced = try abandon()
        try fileManager.removeItem(at: replaced)
        try fileManager.copyItem(at: precious, to: replaced)
        #expect(TemporaryFolder.recover(registry: registry) == .init(unproven: 1))
        #expect(exists(replaced.appending(path: "thesis.txt")))
        #expect(exists(precious.appending(path: "thesis.txt")))
    }

    @Test func linksInsideAreRemovedNotFollowed() throws {
        defer { try? fileManager.removeItem(at: base) }
        let precious = base.appending(path: "Documents", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: precious, withIntermediateDirectories: true)
        let thesis = precious.appending(path: "thesis.txt")
        try Data("mine".utf8).write(to: thesis)
        let folder = try abandon()
        try fileManager.createSymbolicLink(at: folder.appending(path: "folder"), withDestinationURL: precious)
        #expect(link(thesis.path, folder.appending(path: "hard.txt").path) == 0)
        let readOnly = folder.appending(path: "package/assets", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: readOnly, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: readOnly.appending(path: "x"))
        chmod(readOnly.path, 0o555)

        #expect(TemporaryFolder.recover(registry: registry) == .init(removed: 1))
        #expect(!exists(folder))
        #expect(try Data(contentsOf: thesis) == Data("mine".utf8))
    }

    @Test func replacedParentIsNotFollowed() throws {
        defer { try? fileManager.removeItem(at: base) }
        let folder = try abandon()
        let moved = base.appending(path: "moved", directoryHint: .isDirectory)
        try fileManager.moveItem(at: output, to: moved)
        try fileManager.createSymbolicLink(at: output, withDestinationURL: moved)

        #expect(TemporaryFolder.recover(registry: registry) == .init(unproven: 1))
        #expect(exists(moved.appending(path: folder.lastPathComponent).appending(path: "media.mp4")))
    }

    @Test func forgedRecordsRemoveNothing() throws {
        defer { try? fileManager.removeItem(at: base) }
        let folder = try abandon()
        let record = registry.appending(path: try #require(records().first))
        // The folder's name comes from the record's own name, so a copy can't point at anything else.
        try fileManager.copyItem(at: record, to: registry.appending(path: "\(UUID().uuidString).json"))
        try Data("{}".utf8).write(to: registry.appending(path: "..json"))
        try Data("not json".utf8).write(to: registry.appending(path: "\(UUID().uuidString).json"))
        // By name: the registry now also holds the files written above, in no particular order.
        try rewriteRecord(record) { _ in }
        let forged = try JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: Any]
        for directory in ["relative/path", base.path + "/output/../output", ""] {
            var json = try #require(forged)
            json["directory"] = directory
            try JSONSerialization.data(withJSONObject: json).write(to: registry.appending(path: "\(UUID().uuidString).json"))
        }

        #expect(TemporaryFolder.recover(registry: registry) == .init(removed: 1, unproven: 5))
        #expect(!exists(folder))
        #expect(try contents().isEmpty)
        #expect(records() == ["..json"])
    }

    @Test func newerRecordsAndOtherVolumesWait() throws {
        defer { try? fileManager.removeItem(at: base) }
        let folder = try abandon()
        try rewriteRecord { $0["version"] = 2 }
        #expect(TemporaryFolder.recover(registry: registry) == .init(kept: 1))
        try rewriteRecord { $0["version"] = 1; $0["volume"] = UUID().uuidString }
        #expect(TemporaryFolder.recover(registry: registry) == .init(kept: 1), "another volume is mounted there")
        try rewriteRecord { $0["directory"] = "/Volumes/nokren-\(UUID().uuidString)/Movies" }
        #expect(TemporaryFolder.recover(registry: registry) == .init(kept: 1), "its volume isn't connected")
        #expect(exists(folder))

        let record = registry.appending(path: try #require(records().first))
        try fileManager.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -TemporaryFolder.recordLifetime - 60)], ofItemAtPath: record.path)
        TemporaryFolder.recover(registry: registry)
        #expect(records().isEmpty)
        #expect(exists(folder), "only the record expires")
    }

    @Test func unreachableFoldersWaitForAccess() throws {
        defer { try? fileManager.removeItem(at: base) }
        let folder = try abandon()
        chmod(output.path, 0o555)
        #expect(TemporaryFolder.recover(registry: registry) == .init(kept: 1))
        chmod(output.path, 0o755)
        #expect(TemporaryFolder.recover(registry: registry) == .init(removed: 1))
        #expect(!exists(folder))
    }

    @Test func worksWithoutARegistry() throws {
        defer { try? fileManager.removeItem(at: base) }
        let folder = try TemporaryFolder(in: output, registry: URL(filePath: "/dev/null/registry", directoryHint: .isDirectory))
        #expect(exists(folder.url))
        folder.remove()
        #expect(try contents().isEmpty)
    }

    @Test func readOnlyAndMissingDestinationsThrowAndLeaveNoRecord() throws {
        defer { try? fileManager.removeItem(at: base) }
        chmod(output.path, 0o555)
        #expect(throws: POSIXError.self) { try TemporaryFolder(in: output, registry: registry) }
        #expect(throws: POSIXError.self) { try TemporaryFolder(in: base.appending(path: "missing"), registry: registry) }
        chmod(output.path, 0o755)
        #expect(records().isEmpty)
    }

    /// A child keeps the lock after its parent's copy is closed, as it is when the parent is killed.
    @Test func aSurvivingChildKeepsItsFolder() async throws {
        defer { try? fileManager.removeItem(at: base) }
        let lock = base.appending(path: "lock").path
        let descriptor = open(lock, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        #expect(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["30"]
        child.standardInput = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        try child.run()
        close(descriptor)

        #expect(FileLease.acquire(lock) == nil)
        child.terminate()
        child.waitUntilExit()
        #expect(FileLease.acquire(lock) != nil)
    }

    @Test func concurrentOwnersAndCleanersDontCollide() async throws {
        defer { try? fileManager.removeItem(at: base) }
        let (output, registry) = (output, registry)
        let written = await withTaskGroup(of: Bool.self) { group in
            for index in 0..<200 {
                group.addTask {
                    guard let folder = try? TemporaryFolder(in: output, registry: registry) else { return false }
                    defer { folder.remove() }
                    let file = folder.url.appending(path: "f")
                    guard (try? Data("\(index)".utf8).write(to: file)) != nil else { return false }
                    return (try? OutputFile.commit(file, directory: output, baseName: "r", fileExtension: "txt")) != nil
                }
                if index % 5 == 0 { group.addTask { TemporaryFolder.recover(registry: registry); return true } }
            }
            return await group.allSatisfy { $0 }
        }
        #expect(written)
        #expect(try contents().count == 200)
        #expect(Set(try contents().map { try String(contentsOf: output.appending(path: $0), encoding: .utf8) }).count == 200)
        TemporaryFolder.recover(registry: registry)
        #expect(records().isEmpty)
    }
}
