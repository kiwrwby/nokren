import Foundation

/// Results are written into a `TemporaryFolder` in the destination, then moved out with an exclusive rename: nothing is
/// replaced and a crash never leaves a half-written result.
public enum OutputFile {
    static func candidate(directory: URL, baseName: String, fileExtension: String, attempt: Int) -> URL {
        let name = attempt == 1 ? baseName : "\(baseName) \(attempt)"
        let url = directory.appending(path: name)
        return fileExtension.isEmpty ? url : url.appendingPathExtension(fileExtension)
    }

    public static func commit(_ temporary: URL, directory: URL, baseName: String, fileExtension: String) throws -> URL {
        for attempt in 1...10_000 {
            let target = candidate(directory: directory, baseName: baseName, fileExtension: fileExtension, attempt: attempt)
            if renamex_np(temporary.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            var failure = errno
            if failure == ENOTSUP || failure == EINVAL {
                // exFAT/FAT/some SMB volumes lack RENAME_EXCL: reserve the name with an empty file or folder (rename
                // replaces only its own kind), then replace the placeholder.
                var info = stat()
                let isFolder = lstat(temporary.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
                let reserved: Bool
                if isFolder {
                    reserved = mkdir(target.path, 0o755) == 0
                } else {
                    let descriptor = open(target.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o644)
                    reserved = descriptor >= 0
                    if reserved { close(descriptor) }
                }
                if reserved {
                    if rename(temporary.path, target.path) == 0 { return target }
                    failure = errno
                    _ = isFolder ? rmdir(target.path) : unlink(target.path)
                } else {
                    failure = errno
                }
            }
            guard failure == EEXIST else {
                throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO, userInfo: [NSFilePathErrorKey: target.path])
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// Moves `file` into `directory` under a free name; across volumes it is copied, then removed. Blocking, so off the
    /// main thread; cancelling the calling task stops a copy and leaves `file` where it was.
    public static func place(_ file: URL, directory: URL) throws -> URL {
        let ext = file.pathExtension
        let base = file.deletingPathExtension().lastPathComponent
        do {
            return try commit(file, directory: directory, baseName: base, fileExtension: ext)
        } catch let error as POSIXError where error.code == .EXDEV {
            let staging = try TemporaryFolder(in: directory)
            defer { staging.remove() }
            let temporary = staging.url.appending(path: "copy")
            try copy(file, to: temporary)
            let placed = try commit(temporary, directory: directory, baseName: base, fileExtension: ext)
            try? FileManager.default.removeItem(at: file)
            return placed
        }
    }

    /// `FileManager.copyItem` that stops when the task is cancelled. Links are copied as links.
    static func copy(_ source: URL, to target: URL) throws {
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let callback: copyfile_callback_t = { _, _, _, _, _, _ in Task.isCancelled ? COPYFILE_QUIT : COPYFILE_CONTINUE }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW | COPYFILE_EXCL)
        guard copyfile(source.path, target.path, state, flags) != 0 else { return }
        let failure = errno
        try Task.checkCancellation()
        // CocoaError has a localized description, POSIXError an English one.
        if failure == ENOSPC || failure == EDQUOT { throw CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: target.path]) }
        throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO, userInfo: [NSFilePathErrorKey: target.path])
    }

    public static func size(of url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
    }
}
