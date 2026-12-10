import Foundation
import PDFKit
import Testing
@testable import NokrenCore

/// Cache lifecycle: what cleanup may remove, what it must leave, and leases across processes.
@Suite(.serialized)
final class DocumentCacheTests {
    let scratch: URL
    let cache: URL

    init() throws {
        scratch = FileManager.default.temporaryDirectory.appending(path: "nokren-cache-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        cache = scratch.appending(path: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: scratch)
    }

    /// A complete-looking package of `bytes` bytes, last used `age` seconds ago.
    @discardableResult
    func fakePackage(bytes: Int, age: TimeInterval, manifest: Bool = true) throws -> DocumentCache.Entry {
        let key = DocumentPackage.sha256(Data(UUID().uuidString.utf8))
        let url = cache.appending(path: key, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url.appending(path: "document.md"))
        if manifest { try Data("{}".utf8).write(to: url.appending(path: "manifest.json")) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
        return try #require(DocumentCache.entries(in: cache).first { $0.key == key })
    }

    func exists(_ entry: DocumentCache.Entry) -> Bool {
        FileManager.default.fileExists(atPath: entry.url.path)
    }

    @Test func policyEvictsLeastRecentlyUsedAndOldButNeverLeased() async throws {
        let oldest = try fakePackage(bytes: 400_000, age: 5000)
        let older = try fakePackage(bytes: 400_000, age: 4000)
        let recent = try fakePackage(bytes: 400_000, age: 100)
        let expired = try fakePackage(bytes: 1000, age: 40 * 86_400)
        #expect(DocumentCache.entries(in: cache).map(\.key) == [recent, older, oldest, expired].map(\.key))

        var policy = DocumentCacheSettings()
        policy.maxAgeDays = 30
        policy.limitBytes = 900_000
        // Scoped: debug builds keep a local alive to the end of its scope, not its last use.
        do {
            let lease = try #require(try await DocumentCache.sharedLease(for: oldest.key, in: cache))
            let cleanup = DocumentCache.applyPolicy(policy, in: cache)
            // Expired goes by age; then over the limit the LRU one is in use, so the next one goes instead.
            #expect(!exists(expired) && !exists(older))
            #expect(exists(oldest) && exists(recent))
            #expect(cleanup.removed == 2 && cleanup.skipped == 1)
            withExtendedLifetime(lease) {}
        }
        policy.limitBytes = 500_000
        DocumentCache.applyPolicy(policy, in: cache)
        #expect(!exists(oldest) && exists(recent))

        // Zero means no limit.
        policy.limitBytes = 0
        policy.maxAgeDays = 0
        try fakePackage(bytes: 10_000_000, age: 999 * 86_400)
        #expect(DocumentCache.applyPolicy(policy, in: cache).removed == 0)
    }

    @Test func cleanupNeverLeavesTheCache() throws {
        let outside = scratch.appending(path: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let precious = outside.appending(path: "original.pdf")
        try Data("original".utf8).write(to: precious)

        // A package containing a link out, a key-named link to a folder outside, and an unrelated folder.
        let package = try fakePackage(bytes: 10, age: 0)
        try FileManager.default.createSymbolicLink(at: package.url.appending(path: "assets"), withDestinationURL: outside)
        let keyLink = cache.appending(path: DocumentPackage.sha256(Data("link".utf8)))
        try FileManager.default.createSymbolicLink(at: keyLink, withDestinationURL: outside)
        let unrelated = cache.appending(path: "Notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: true)

        #expect(DocumentCache.entries(in: cache).map(\.key) == [package.key])
        #expect(package.bytes < 100_000, "a link out must not count the target's size")
        #expect(DocumentCache.clear(in: cache).removed == 1)
        #expect(try Data(contentsOf: precious) == Data("original".utf8))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: keyLink.path)) != nil)
    }

    @Test func leftoversAndDamagedPackagesAreRemoved() async throws {
        let fileManager = FileManager.default
        let trash = cache.appending(path: ".trash-\(UUID().uuidString)", directoryHint: .isDirectory)
        let deadStaging = cache.appending(path: ".staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        let liveStaging = cache.appending(path: ".staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in [trash, deadStaging, liveStaging] { try fileManager.createDirectory(at: folder, withIntermediateDirectories: true) }
        try fileManager.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: deadStaging.path)
        let orphanLock = DocumentCache.lockURL(for: DocumentPackage.sha256(Data("gone".utf8)), in: cache)
        try Data().write(to: orphanLock)
        let damaged = try fakePackage(bytes: 10, age: 0, manifest: false)
        #expect(damaged.isIncomplete)

        DocumentCache.applyPolicy(DocumentCacheSettings(), in: cache)
        #expect(!fileManager.fileExists(atPath: trash.path) && !fileManager.fileExists(atPath: deadStaging.path))
        #expect(fileManager.fileExists(atPath: liveStaging.path), "a build in progress keeps its staging folder")
        #expect(!fileManager.fileExists(atPath: orphanLock.path))
        #expect(!exists(damaged))

        // A real package whose manifest was lost: the next conversion replaces it, no cleanup needed.
        let pdf = scratch.appending(path: "note.pdf")
        DocumentFixtures.textPDF(DocumentFixtures.paragraph("A short note about caches."), to: pdf)
        let converter = DocumentConverter(cacheDirectory: cache)
        let package = try await converter.package(for: pdf, options: DocumentOptions(preset: .fast)) { _ in }
        try fileManager.removeItem(at: package.appending(path: "manifest.json"))
        let rebuilt = try await converter.package(for: pdf, options: DocumentOptions(preset: .fast)) { _ in }
        #expect(fileManager.fileExists(atPath: rebuilt.appending(path: "manifest.json").path))
    }

    @Test func aLeaseFromAnotherProcessBlocksEviction() async throws {
        let package = try fakePackage(bytes: 10, age: 0)
        let lock = DocumentCache.lockURL(for: package.key, in: cache)
        let ready = scratch.appending(path: "ready")
        // perl's flock is flock(2): a shared lock held by a separate process, as the CLI would hold one.
        let holder = Process()
        holder.executableURL = URL(filePath: "/usr/bin/perl")
        holder.arguments = ["-e", #"use Fcntl ":flock"; open(my $f, ">>", $ARGV[0]) or die; flock($f, LOCK_SH) or die; open(my $r, ">", $ARGV[1]); close($r); sleep 30"#,
                            lock.path, ready.path]
        try holder.run()
        defer { holder.terminate() }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: ready.path) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(FileManager.default.fileExists(atPath: ready.path))

        #expect(DocumentCache.clear(in: cache).skipped == 1)
        #expect(exists(package))
        holder.terminate()
        holder.waitUntilExit()
        #expect(DocumentCache.clear(in: cache).removed == 1)
        #expect(!exists(package))
    }

    @Test func encryptedPackagesNeedThePasswordBeforeAndAfterCleanup() async throws {
        let plain = scratch.appending(path: "plain.pdf")
        DocumentFixtures.textPDF(DocumentFixtures.paragraph("Synthetic salary table for the cache test."), to: plain)
        let locked = scratch.appending(path: "salary.pdf")
        let password = "synthetic-cache-pass-7731"
        PDFDocument(url: plain)!.write(to: locked, withOptions: [.userPasswordOption: password, .ownerPasswordOption: "synthetic-owner-7731"])
        let before = try DocumentPackage.sha256(file: locked)
        let converter = DocumentConverter(cacheDirectory: cache)
        let options = DocumentOptions(preset: .agent)

        do {
            let cached = try await converter.packageWithLease(for: locked, options: options, password: password) { _ in }
            // The password is never written anywhere in the cache (manifest, index, chunks, lock files).
            let files = try FileManager.default.subpathsOfDirectory(atPath: cache.path)
            for file in files {
                let data = (try? Data(contentsOf: cache.appending(path: file))) ?? Data()
                #expect(data.range(of: Data(password.utf8)) == nil, "password in \(file)")
            }
            // In use: clearing leaves it, and a hit without the password still fails.
            #expect(DocumentCache.clear(in: cache).skipped == 1)
            await #expect(throws: DocumentError.passwordRequired("salary.pdf")) { try await converter.package(for: locked, options: options) { _ in } }
            await #expect(throws: DocumentError.wrongPassword("salary.pdf")) { try await converter.package(for: locked, options: options, password: "nope") { _ in } }
            withExtendedLifetime(cached) {}
        }

        let cleared = DocumentCache.clear(in: cache)
        #expect(cleared.removed == 1, "\(cleared) \(DocumentCache.entries(in: cache))")
        await #expect(throws: DocumentError.passwordRequired("salary.pdf")) { try await converter.package(for: locked, options: options) { _ in } }
        #expect(try DocumentPackage.sha256(file: locked) == before)
    }

    /// What the app does with a password from the document sheet.
    @MainActor @Test func aPasswordFromTheAppReachesTheJobAndNoFile() async throws {
        let plain = scratch.appending(path: "plain.pdf")
        DocumentFixtures.textPDF(DocumentFixtures.paragraph("Synthetic salary table for the app test."), to: plain)
        let password = "synthetic-app-pass-138"
        let locked = scratch.appending(path: "salary.pdf"), other = scratch.appending(path: "other.pdf")
        PDFDocument(url: plain)!.write(to: locked, withOptions: [.userPasswordOption: password, .ownerPasswordOption: "synthetic-owner-138"])
        PDFDocument(url: plain)!.write(to: other, withOptions: [.userPasswordOption: "another", .ownerPasswordOption: "synthetic-owner-138"])
        #expect(await DocumentPasswords.locked([plain, locked, other]) == [locked, other])
        #expect(await DocumentPasswords.locked([locked, other], password: password) == [other])

        let passwords = DocumentPasswords()
        var engine = JobEngine(passwords: passwords)
        engine.documents = DocumentConverter(cacheDirectory: cache)
        let queue = JobQueue(runner: engine.run)
        let state = scratch.appending(path: "state", directoryHint: .isDirectory)
        let history = HistoryStore(fileURL: state.appending(path: "history.json"))
        queue.onFinish = { history.record($0) }
        queue.onChange = { history.trackUnfinished { queue.jobs } }
        passwords.add(password, for: [locked])
        let spec = JobSpec.convertDocument(DocumentConversionRequest(source: locked, destinationDirectory: scratch.appending(path: "out"), options: DocumentOptions()))
        let job = queue.enqueue(spec)
        history.flushUnfinished()
        func states() throws -> [Data] { try FileManager.default.contentsOfDirectory(at: state, includingPropertiesForKeys: nil).map { try Data(contentsOf: $0) } }
        #expect(try !states().isEmpty)
        #expect(try states().allSatisfy { $0.range(of: Data(password.utf8)) == nil })
        await queue.waitUntilIdle()
        guard case .succeeded(let outcome) = job.state else { Issue.record("\(job.state)"); return }
        #expect(try String(contentsOf: #require(outcome.outputs.first), encoding: .utf8).contains("Synthetic salary"))
        #expect(try states().allSatisfy { $0.range(of: Data(password.utf8)) == nil })

        passwords.removeAll()
        let retried = queue.enqueue(spec)
        await queue.waitUntilIdle()
        guard case .failed(let failure) = retried.state else { Issue.record("\(retried.state)"); return }
        #expect(failure.message == DocumentError.passwordRequired("salary.pdf").localizedDescription)
    }

    @Test func publishedOutputSurvivesClearing() async throws {
        let pdf = scratch.appending(path: "report.pdf")
        DocumentFixtures.textPDF(DocumentFixtures.paragraph("Quarterly report text."), to: pdf)
        let out = scratch.appending(path: "out", directoryHint: .isDirectory)
        let converter = DocumentConverter(cacheDirectory: cache)
        let outcome = try await converter.run(DocumentConversionRequest(source: pdf, destinationDirectory: out, options: DocumentOptions(preset: .agent))) { _ in }
        #expect(DocumentCache.clear(in: cache).removed == 1)
        #expect(DocumentCache.entries(in: cache).isEmpty)
        #expect(FileManager.default.fileExists(atPath: outcome.outputs[0].appending(path: "document.md").path))
        #expect(FileManager.default.fileExists(atPath: pdf.path))
    }
}
