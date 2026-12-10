import Darwin
import Foundation

/// The hidden folder `.nokren-<UUID>` a job writes into before publishing its result with one rename out of it. Because
/// a result leaves the folder, removing the folder can't remove a result.
///
/// Each folder has a record, `<UUID>.json` in `registry`, that the owning process keeps locked (`FileLease`) while it
/// works. `recover` removes the folders of owners that died. It looks only where a record points, and only removes a
/// folder that is provably the one Nokren created: named after its record, on the same volume, with the creation time
/// (and, where the file system keeps them, the inode) the record holds. Anything else stays where it is.
///
/// The record is written before the folder exists and gets its identity right after `mkdir`, before anything is put
/// inside, so a crash in between leaves at most an empty folder.
public final class TemporaryFolder: @unchecked Sendable {
    public let url: URL
    private let record: Record
    private let recordPath: String
    private let lease: FileLease?

    public static var registry: URL {
        URL.applicationSupportDirectory.appending(path: "Nokren/temporary", directoryHint: .isDirectory)
    }

    struct Identity: Codable, Equatable {
        var seconds: Int
        var nanoseconds: Int
        /// nil on volumes that don't keep file IDs across mounts (exFAT, FAT).
        var inode: UInt64?
    }

    struct Record: Codable, Equatable {
        static let currentVersion = 1

        var version = currentVersion
        /// The parent folder with every symlink resolved; recovery refuses a path that has gained one since.
        var directory: String
        var volume: String?
        var identity: Identity?
    }

    /// Works without a record when the registry can't be written (agent sandboxes): such a folder is still removed by
    /// its owner, only a crash leaves it for good.
    public init(in directory: URL, registry: URL = TemporaryFolder.registry) throws {
        let id = UUID().uuidString
        let name = Self.folderName(id)
        guard let resolved = realpath(directory.path, nil) else { throw Self.failure(errno, directory.path) }
        defer { free(resolved) }
        var record = Record(directory: String(cString: resolved))
        url = directory.appending(path: name, directoryHint: .isDirectory)
        recordPath = registry.appending(path: "\(id).json").path
        try? FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true)
        lease = FileLease.acquire(recordPath)

        let parent = open(record.directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parent >= 0 else {
            let code = errno
            unlink(recordPath)
            throw Self.failure(code, directory.path)
        }
        defer { close(parent) }
        let volume = Volume(of: parent)
        record.volume = volume.uuid
        Self.write(record, to: lease)
        guard mkdirat(parent, name, 0o700) == 0 else {
            let code = errno
            unlink(recordPath)
            throw Self.failure(code, directory.path)
        }
        var info = stat()
        if fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            record.identity = Identity(info, persistentIDs: volume.persistentIDs)
            Self.write(record, to: lease)
        }
        self.record = record
    }

    /// For `ProcessRunner.run(holding:)`.
    var childInput: FileHandle? { lease?.standardInput }

    /// Call once no child writes here any more. A folder that can't be removed now (its volume was disconnected) keeps
    /// its record for `recover`.
    public func remove() {
        guard lease == nil || lease!.descriptor >= 0 else { return }
        if Self.removeFolder(named: url.lastPathComponent, record) != .later { unlink(recordPath) }
        lease?.release()
    }

    deinit {
        lease?.release()
    }

    // MARK: Recovery

    public struct Recovery: Equatable, Sendable {
        public var removed = 0
        /// Still in use, or on a volume that isn't connected.
        public var kept = 0
        /// What the record named is gone or isn't the folder Nokren created; it was left alone and the record dropped.
        public var unproven = 0
    }

    /// How long a record waits for a volume that doesn't come back. Only the record is dropped.
    static let recordLifetime: TimeInterval = 180 * 86_400

    /// Blocking file system work: call off the main thread. Safe to repeat, to interrupt and to run in several processes.
    @discardableResult
    public static func recover(registry: URL = TemporaryFolder.registry, limit: Int = 500) -> Recovery {
        var recovery = Recovery()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: registry.path)) ?? []
        let ids = names.lazy.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.filter { UUID(uuidString: $0)?.uuidString == $0 }
        for id in ids.prefix(limit) {
            let path = registry.appending(path: "\(id).json").path
            guard let lease = FileLease.acquire(path) else {
                recovery.kept += 1
                continue
            }
            defer { lease.release() }
            let data = (try? lease.standardInput.read(upToCount: 1 << 16)) ?? Data()
            struct Versioned: Decodable { var version: Int }
            if let version = try? JSONDecoder().decode(Versioned.self, from: data).version, version > Record.currentVersion {
                recovery.kept += 1
                continue
            }
            guard let record = try? JSONDecoder().decode(Record.self, from: data) else {
                unlink(path)
                recovery.unproven += 1
                continue
            }
            switch removeFolder(named: folderName(id), record) {
            case .removed:
                unlink(path)
                recovery.removed += 1
            case .unproven:
                unlink(path)
                recovery.unproven += 1
            case .later:
                recovery.kept += 1
                var info = stat()
                if fstat(lease.descriptor, &info) == 0, Date().timeIntervalSince1970 - Double(info.st_mtimespec.tv_sec) > recordLifetime { unlink(path) }
            }
        }
        return recovery
    }

    private enum Removal { case removed, unproven, later }

    private static func removeFolder(named name: String, _ record: Record) -> Removal {
        guard record.directory.hasPrefix("/") else { return .unproven }
        let parent = open(record.directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard parent >= 0 else {
            if [EACCES, EPERM].contains(errno) { return .later }
            return Volume.isMounted(record.volume, holding: record.directory) ? .unproven : .later
        }
        defer { close(parent) }
        let volume = Volume(of: parent)
        // Another volume under the same path: ours may come back.
        guard volume.uuid == record.volume else { return .later }
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return errno == ENOENT ? .unproven : .later }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else { return .unproven }
        guard let identity = record.identity else {
            return unlinkat(parent, name, AT_REMOVEDIR) == 0 ? .removed : .unproven
        }
        guard Identity(info, persistentIDs: identity.inode != nil) == identity else { return .unproven }
        let folder = openat(parent, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard folder >= 0 else { return .later }
        defer { close(folder) }
        // What was opened is what was checked, whatever happened to the name in between.
        var opened = stat()
        guard fstat(folder, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino else { return .unproven }
        guard removeContents(of: folder, device: info.st_dev), unlinkat(parent, name, AT_REMOVEDIR) == 0 else { return .later }
        return .removed
    }

    /// Through descriptors, so a link or a swapped folder never leads outside; links are removed, not followed.
    private static func removeContents(of folder: Int32, device: dev_t, depth: Int = 0) -> Bool {
        // Copies keep their source's mode; a read-only folder inside can't be emptied otherwise.
        fchmod(folder, 0o700)
        let listing = openat(folder, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard depth < 64, listing >= 0, let stream = fdopendir(listing) else { return false }
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != ".", name != ".." { names.append(name) }
        }
        closedir(stream)
        var emptied = true
        for name in names {
            var info = stat()
            guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            guard info.st_mode & S_IFMT == S_IFDIR else {
                emptied = unlinkat(folder, name, 0) == 0 && emptied
                continue
            }
            let child = openat(folder, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard info.st_dev == device, child >= 0 else {
                if child >= 0 { close(child) }
                emptied = false
                continue
            }
            let childEmptied = removeContents(of: child, device: device, depth: depth + 1)
            close(child)
            emptied = childEmptied && unlinkat(folder, name, AT_REMOVEDIR) == 0 && emptied
        }
        return emptied
    }

    // MARK: Helpers

    static func folderName(_ id: String) -> String { ".nokren-\(id)" }

    /// Rewritten in place; the version with an identity is the longer one, so nothing needs truncating and a reader never
    /// sees an empty record.
    private static func write(_ record: Record, to lease: FileLease?) {
        guard let lease, let data = try? JSONEncoder().encode(record) else { return }
        _ = data.withUnsafeBytes { pwrite(lease.descriptor, $0.baseAddress, $0.count, 0) }
    }

    private static func failure(_ code: Int32, _ path: String) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO, userInfo: [NSFilePathErrorKey: path])
    }
}

private extension TemporaryFolder.Identity {
    init(_ info: stat, persistentIDs: Bool) {
        self.init(seconds: info.st_birthtimespec.tv_sec, nanoseconds: info.st_birthtimespec.tv_nsec, inode: persistentIDs ? info.st_ino : nil)
    }
}

/// Device numbers are handed out per mount, so a volume is recognised by its UUID.
private struct Volume {
    var uuid: String?
    var persistentIDs = false

    init(of descriptor: Int32) {
        var info = statfs()
        guard fstatfs(descriptor, &info) == 0 else { return }
        let mountPoint = withUnsafeBytes(of: &info.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let values = try? URL(filePath: mountPoint, directoryHint: .isDirectory).resourceValues(forKeys: [.volumeUUIDStringKey, .volumeSupportsPersistentIDsKey])
        uuid = values?.volumeUUIDString
        persistentIDs = values?.volumeSupportsPersistentIDs ?? false
    }

    /// Whether the nearest existing ancestor of `path` is on the volume: then the folder is gone, not just unreachable.
    static func isMounted(_ uuid: String?, holding path: String) -> Bool {
        var ancestor = path as NSString
        while ancestor.length > 1 {
            ancestor = ancestor.deletingLastPathComponent as NSString
            let descriptor = open(ancestor as String, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard descriptor >= 0 else { continue }
            defer { close(descriptor) }
            return Volume(of: descriptor).uuid == uuid
        }
        return false
    }
}
