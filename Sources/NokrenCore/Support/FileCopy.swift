import Foundation

/// Compiled into the Share extension too, so nothing here uses the rest of NokrenCore.
enum FileCopy {
    /// `FileManager.copyItem` that can be stopped: a stopped copy throws `CancellationError` and leaves what it had written
    /// to the caller. Links are copied as links.
    static func copy(_ source: URL, to target: URL, isCancelled: @escaping () -> Bool = { Task.isCancelled }) throws {
        if isCancelled() { throw CancellationError() }
        if clonefile(source.path, target.path, UInt32(CLONE_NOFOLLOW)) == 0 { return }
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let stop = Stop(isCancelled)
        let callback: copyfile_callback_t = { what, stage, _, _, _, context in
            let code = errno
            let stop = Unmanaged<Stop>.fromOpaque(context!).takeUnretainedValue()
            // After an error, "continue" skips the file and reports success, or on a full disk writes again forever.
            // An extended attribute the target can't hold is no reason to fail.
            if stage == COPYFILE_ERR, what != COPYFILE_COPY_XATTR {
                stop.failure = code
                return COPYFILE_QUIT
            }
            return stop.isRequested() ? COPYFILE_QUIT : COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(stop).toOpaque())
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW | COPYFILE_EXCL)
        let (status, code) = withExtendedLifetime(stop) { (copyfile(source.path, target.path, state, flags), errno) }
        let failure = stop.failure ?? code
        guard status != 0 else { return }
        if isCancelled() { throw CancellationError() }
        // CocoaError has a localized description, POSIXError an English one.
        if failure == ENOSPC || failure == EDQUOT { throw CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: target.path]) }
        if failure == EACCES { throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: source.path]) }
        throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO, userInfo: [NSFilePathErrorKey: target.path])
    }

    struct Tally: Equatable {
        var entries = 0
        var bytes: Int64 = 0
    }

    /// Entries and regular-file bytes under `path`, links not followed. nil if part of it can't be read. Leaves out the
    /// `._` files that exFAT and FAT add for extended attributes.
    static func tally(_ path: String) -> Tally? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        var tally = Tally(entries: 1, bytes: info.st_mode & S_IFMT == S_IFREG ? Int64(info.st_size) : 0)
        guard info.st_mode & S_IFMT == S_IFDIR else { return tally }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        for name in names where !name.hasPrefix("._") {
            guard let inner = Self.tally(path + "/" + name) else { return nil }
            tally.entries += inner.entries
            tally.bytes += inner.bytes
        }
        return tally
    }

    private final class Stop {
        let isRequested: () -> Bool
        var failure: Int32?
        init(_ isRequested: @escaping () -> Bool) { self.isRequested = isRequested }
    }
}
