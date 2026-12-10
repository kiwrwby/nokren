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
        let callback: copyfile_callback_t = { _, _, _, _, _, context in
            Unmanaged<Stop>.fromOpaque(context!).takeUnretainedValue().isRequested() ? COPYFILE_QUIT : COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(stop).toOpaque())
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW | COPYFILE_EXCL)
        let (status, failure) = withExtendedLifetime(stop) { (copyfile(source.path, target.path, state, flags), errno) }
        guard status != 0 else { return }
        if isCancelled() { throw CancellationError() }
        // CocoaError has a localized description, POSIXError an English one.
        if failure == ENOSPC || failure == EDQUOT { throw CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: target.path]) }
        throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO, userInfo: [NSFilePathErrorKey: target.path])
    }

    private final class Stop {
        let isRequested: () -> Bool
        init(_ isRequested: @escaping () -> Bool) { self.isRequested = isRequested }
    }
}
