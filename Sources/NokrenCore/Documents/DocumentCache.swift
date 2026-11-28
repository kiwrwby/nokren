import Foundation

/// Zero disables a limit.
public struct DocumentCacheSettings: Codable, Sendable, Equatable {
    public var limitBytes: Int = 2_000_000_000
    public var maxAgeDays: Int = 30

    public init() {}

    /// Field by field with defaults, so settings saved before new fields exist survive.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        limitBytes = try container.decodeIfPresent(Int.self, forKey: .limitBytes) ?? 2_000_000_000
        maxAgeDays = try container.decodeIfPresent(Int.self, forKey: .maxAgeDays) ?? 30
    }
}

/// Readers, copiers and builders hold a shared flock on `<key>.lock`, taken before checking that the package
/// exists; cleanup locks exclusively and skips packages it can't lock.
public enum DocumentCache {
    public static let defaultDirectory = URL.cachesDirectory.appending(path: "Nokren/documents", directoryHint: .isDirectory)

    public final class Lease {
        private var descriptor: Int32

        fileprivate init(descriptor: Int32) {
            self.descriptor = descriptor
        }

        func release() {
            guard descriptor >= 0 else { return }
            flock(descriptor, LOCK_UN)
            close(descriptor)
            descriptor = -1
        }

        deinit {
            release()
        }
    }

    public struct Entry: Sendable, Equatable {
        public let key: String
        public let url: URL
        public let bytes: Int64
        /// Set at build and on every cache hit: the least-recently-used marker.
        public let lastUse: Date
        public let isIncomplete: Bool
    }

    static func isKey(_ name: String) -> Bool {
        name.utf8.count == 64 && name.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func lockURL(for key: String, in directory: URL) -> URL {
        directory.appending(path: "\(key).lock")
    }

    /// Cleanup unlinks a lock file once the package is gone, so a lock is valid only if the path still names the
    /// inode we locked.
    private static func lock(_ path: String, _ operation: Int32) -> Lease? {
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o644)
        guard descriptor >= 0 else { return nil }
        var held = stat()
        var current = stat()
        if flock(descriptor, operation | LOCK_NB) == 0, fstat(descriptor, &held) == 0, lstat(path, &current) == 0,
           held.st_dev == current.st_dev, held.st_ino == current.st_ino {
            return Lease(descriptor: descriptor)
        }
        close(descriptor)
        return nil
    }

    static func sharedLease(for key: String, in directory: URL) async throws -> Lease? {
        let path = lockURL(for: key, in: directory).path
        for _ in 0..<100 {
            if let lease = lock(path, LOCK_SH) { return lease }
            try await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    /// A build can't rename its staging folder onto a non-empty one.
    static func removeIfDamaged(_ key: String, in directory: URL) {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.appending(path: key).path),
              let entry = entries(in: directory).first(where: { $0.key == key && $0.isIncomplete }) else { return }
        var cleanup = Cleanup()
        evict(entry, in: directory, into: &cleanup)
    }

    public static func entries(in directory: URL = defaultDirectory) -> [Entry] {
        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let contents = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return [] }
        var result: [Entry] = []
        for url in contents where isKey(url.lastPathComponent) {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isDirectory == true, values.isSymbolicLink != true else { continue }
            result.append(Entry(key: url.lastPathComponent, url: url, bytes: directorySize(url),
                                lastUse: values.contentModificationDate ?? .distantPast,
                                isIncomplete: !fileManager.fileExists(atPath: url.appending(path: "manifest.json").path)))
        }
        return result.sorted { $0.lastUse > $1.lastUse }
    }

    /// The enumerator doesn't follow symlinks, so a link can't make cleanup count or remove anything outside the cache.
    static func directorySize(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    public struct Cleanup: Sendable, Equatable {
        public var removed = 0
        public var freedBytes: Int64 = 0
        public var skipped = 0
    }

    @discardableResult
    public static func clear(in directory: URL = defaultDirectory) -> Cleanup {
        // Blocking: a policy run in progress finishes first, then everything left goes.
        let path = directory.appending(path: ".cleanup.lock").path
        guard FileManager.default.fileExists(atPath: directory.path) else { return Cleanup() }
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o644)
        guard descriptor >= 0 else { return Cleanup() }
        defer { close(descriptor) }
        flock(descriptor, LOCK_EX)
        var cleanup = Cleanup()
        for entry in entries(in: directory) { evict(entry, in: directory, into: &cleanup) }
        removeLeftovers(in: directory)
        return cleanup
    }

    /// Two cleaners working from the same snapshot would remove more than the limit requires, so a second one does
    /// nothing.
    @discardableResult
    public static func applyPolicy(_ settings: DocumentCacheSettings, in directory: URL = defaultDirectory) -> Cleanup {
        guard FileManager.default.fileExists(atPath: directory.path),
              let guardLease = lock(directory.appending(path: ".cleanup.lock").path, LOCK_EX) else { return Cleanup() }
        return withExtendedLifetime(guardLease) {
            removeLeftovers(in: directory)
            removeAbandonedFigureScratch()
            var cleanup = Cleanup()
            var kept: [Entry] = []
            let cutoff = settings.maxAgeDays > 0 ? Date(timeIntervalSinceNow: -Double(settings.maxAgeDays) * 86_400) : .distantPast
            for entry in entries(in: directory) {
                if entry.isIncomplete || entry.lastUse < cutoff {
                    if !evict(entry, in: directory, into: &cleanup, unlessUsedSince: entry.lastUse) { kept.append(entry) }
                } else {
                    kept.append(entry)
                }
            }
            guard settings.limitBytes > 0 else { return cleanup }
            var total = kept.reduce(0) { $0 + $1.bytes }
            for entry in kept.reversed() where total > Int64(settings.limitBytes) {
                if evict(entry, in: directory, into: &cleanup, unlessUsedSince: entry.lastUse) { total -= entry.bytes }
            }
            return cleanup
        }
    }

    /// One rename first: a crash mid-delete leaves `.trash-*`, never a half package where a reader would look.
    @discardableResult
    private static func evict(_ entry: Entry, in directory: URL, into cleanup: inout Cleanup, unlessUsedSince listed: Date? = nil) -> Bool {
        let lockPath = lockURL(for: entry.key, in: directory).path
        guard let lease = lock(lockPath, LOCK_EX) else {
            cleanup.skipped += 1
            return false
        }
        return withExtendedLifetime(lease) {
            if let listed, let now = try? entry.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               now > listed {
                return false
            }
            let trash = directory.appending(path: ".trash-\(UUID().uuidString)", directoryHint: .isDirectory)
            guard rename(entry.url.path, trash.path) == 0 else { return false }
            // Unlinked while still held: a reader that opened the old inode sees the mismatch and retries.
            unlink(lockPath)
            try? FileManager.default.removeItem(at: trash)
            cleanup.removed += 1
            cleanup.freedBytes += entry.bytes
            return true
        }
    }

    /// A live extraction adds files as it goes, so a day without a change means nobody owns the folder.
    static func removeAbandonedFigureScratch() {
        let fileManager = FileManager.default
        let temporary = fileManager.temporaryDirectory
        guard let contents = try? fileManager.contentsOfDirectory(at: temporary, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for url in contents where url.lastPathComponent.hasPrefix("nokren-assets-") {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < Date(timeIntervalSinceNow: -86_400) { try? fileManager.removeItem(at: url) }
        }
    }

    /// `.staging-*` older than an hour: a live build writes its staging folder in seconds.
    static func removeLeftovers(in directory: URL) {
        let fileManager = FileManager.default
        guard let contents = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for url in contents {
            let name = url.lastPathComponent
            if name.hasPrefix(".trash-") {
                try? fileManager.removeItem(at: url)
            } else if name.hasPrefix(".staging-") {
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if modified < Date(timeIntervalSinceNow: -3600) { try? fileManager.removeItem(at: url) }
            } else if name.hasSuffix(".lock"), isKey(String(name.dropLast(5))) {
                removeLockIfUnused(String(name.dropLast(5)), in: directory)
            }
        }
    }

    /// The package check is under the lock: a build holds it shared until its package is in place.
    static func removeLockIfUnused(_ key: String, in directory: URL) {
        let path = lockURL(for: key, in: directory).path
        guard FileManager.default.fileExists(atPath: path),
              !FileManager.default.fileExists(atPath: directory.appending(path: key).path),
              let lease = lock(path, LOCK_EX) else { return }
        withExtendedLifetime(lease) {
            if !FileManager.default.fileExists(atPath: directory.appending(path: key).path) { unlink(path) }
        }
    }
}
