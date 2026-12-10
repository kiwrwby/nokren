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
                var placeholder = stat()
                if reserved, lstat(target.path, &placeholder) == 0 {
                    if rename(temporary.path, target.path) == 0 { return target }
                    failure = errno
                    // Only our placeholder, still empty: someone may have written to that name in between.
                    var now = stat()
                    if lstat(target.path, &now) == 0, now.st_ino == placeholder.st_ino, now.st_dev == placeholder.st_dev {
                        _ = isFolder ? rmdir(target.path) : (now.st_size == 0 ? unlink(target.path) : 0)
                    }
                } else if reserved {
                    failure = errno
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
            try FileCopy.copy(file, to: temporary)
            // The source goes only once a copy as large as it, entry for entry, carries the result's name.
            guard let original = FileCopy.tally(file.path), FileCopy.tally(temporary.path) == original else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
            }
            let placed = try commit(temporary, directory: directory, baseName: base, fileExtension: ext)
            try? FileManager.default.removeItem(at: file)
            return placed
        }
    }

    public static func size(of url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
    }
}
