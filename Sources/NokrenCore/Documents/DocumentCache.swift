import Foundation

/// Limits for the document conversion cache. Zero disables a limit.
public struct DocumentCacheSettings: Codable, Sendable, Equatable {
    /// Maximum total size of cached packages; 0 = unlimited.
    public var limitBytes: Int = 2_000_000_000
    /// Packages untouched for longer than this many days are removed on the next cleanup; 0 = keep forever.
    public var maxAgeDays: Int = 30

    public init() {}

    /// Field by field with defaults, so settings saved before new fields exist survive.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        limitBytes = try container.decodeIfPresent(Int.self, forKey: .limitBytes) ?? 2_000_000_000
        maxAgeDays = try container.decodeIfPresent(Int.self, forKey: .maxAgeDays) ?? 30
    }
}

/// The lifecycle of `~/Library/Caches/Nokren/documents`: listing, manual clearing, and age + size
/// cleanup. Only entries this cache created are touched (folders named by a 64-hex cache key, their
/// `.lock` files, `.staging-*` and `.trash-*`), never originals or published output.
///
/// The app and the CLI share the cache. Whoever reads, copies or builds a package holds a shared
/// flock on `<key>.lock`, taken *before* checking that the package exists. Cleanup takes the same
/// lock exclusively and skips a package it can't lock, so nothing is removed from under a reader.
public enum DocumentCache {
    public static let defaultDirectory = URL.cachesDirectory.appending(path: "Nokren/documents", directoryHint: .isDirectory)

    /// A flock on one `<key>.lock`. Released when it deinits.
    public final class Lease {
        private var descriptor: Int32

        fileprivate init(descriptor: Int32) {
            self.descriptor = descriptor
        }

        /// Releases early; deinit does the same.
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
        /// The package folder's modification time: set when the package is built and on every cache
        /// hit, so it is the least-recently-used marker.
        public let lastUse: Date
        /// No manifest: a package that was damaged on disk. Never served, removed by cleanup.
        public let isIncomplete: Bool
    }

    static func isKey(_ name: String) -> Bool {
        name.utf8.count == 64 && name.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func lockURL(for key: String, in directory: URL) -> URL {
        directory.appending(path: "\(key).lock")
    }

    /// Non-blocking flock of `path`. Cleanup unlinks a lock file once the package is gone, so a lock is
    /// only valid if the path still names the inode we locked; otherwise a reader and a cleaner could
    /// each hold "the" lock on different inodes.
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

    /// A shared lease on `key`, retrying while a cleanup removes that package (one folder, a short
    /// hold). nil only if the lock can't be created or a cleanup holds it for seconds.
    static func sharedLease(for key: String, in directory: URL) async throws -> Lease? {
        let path = lockURL(for: key, in: directory).path
        for _ in 0..<100 {
            if let lease = lock(path, LOCK_SH) { return lease }
            try await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    /// Removes the folder at `key` when it has no manifest (damaged on disk): a build can't rename its
    /// staging folder onto a non-empty one, so it would fail until the next cleanup.
    static func removeIfDamaged(_ key: String, in directory: URL) {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.appending(path: key).path),
              let entry = entries(in: directory).first(where: { $0.key == key && $0.isIncomplete }) else { return }
        var cleanup = Cleanup()
        evict(entry, in: directory, into: &cleanup)
    }

    // MARK: Listing

    /// Every package in the cache (complete or damaged), most recently used first.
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

    /// Bytes of regular files under `url`. The enumerator doesn't follow symlinks, so a link inside a
    /// package can't make it count (or later remove) anything outside the cache.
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

    // MARK: Cleanup

    public struct Cleanup: Sendable, Equatable {
        public var removed = 0
        public var freedBytes: Int64 = 0
        /// Packages that would have been removed but were in use.
        public var skipped = 0
    }

    /// Removes every package that isn't in use, here or in another process.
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

    /// Age first, then size, least recently used first. A package in use is skipped and counts
    /// towards the next run. When another process is already cleaning up, this run does nothing:
    /// two cleaners working from the same snapshot would remove more than the limit requires.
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

    /// Moves the package out of its key path in one rename, then deletes it: a crash mid-delete leaves
    /// a `.trash-*` folder, never a half package where a reader would look. With `unlessUsedSince`,
    /// a package touched after the listing (a cache hit that already finished) is kept.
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

    /// Figure scratch folders (`nokren-assets-*` in the temporary directory) of builds that were killed;
    /// a cancelled build removes its own. A live extraction adds files as it goes, so a day without a
    /// change means nobody owns the folder.
    static func removeAbandonedFigureScratch() {
        let fileManager = FileManager.default
        let temporary = fileManager.temporaryDirectory
        guard let contents = try? fileManager.contentsOfDirectory(at: temporary, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for url in contents where url.lastPathComponent.hasPrefix("nokren-assets-") {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < Date(timeIntervalSinceNow: -86_400) { try? fileManager.removeItem(at: url) }
        }
    }

    /// `.trash-*` (a delete that didn't finish), `.staging-*` older than an hour (a build killed before
    /// its rename; a live build writes its staging folder in seconds), and lock files with no package.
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

    /// Unlinks `<key>.lock` when there is no package and nobody holds the lock. The package check is
    /// under the lock: a build holds it shared until its package is in place.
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
