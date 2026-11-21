import Foundation

/// Output files are written to a hidden temp file in the destination folder and then moved into place
/// with an exclusive rename, so an existing file is never replaced and a crash never leaves a half-written result.
public enum OutputFile {
    /// Finder-style candidates: "name.ext", "name 2.ext", "name 3.ext", …
    static func candidate(directory: URL, baseName: String, fileExtension: String, attempt: Int) -> URL {
        let name = attempt == 1 ? baseName : "\(baseName) \(attempt)"
        let url = directory.appending(path: name)
        return fileExtension.isEmpty ? url : url.appendingPathExtension(fileExtension)
    }

    public static func temporaryURL(in directory: URL, fileExtension: String) -> URL {
        directory.appending(path: ".nokren-\(UUID().uuidString)").appendingPathExtension(fileExtension)
    }

    /// Moves `temporary` to the first free name. Throws if the destination folder is unwritable.
    public static func commit(_ temporary: URL, directory: URL, baseName: String, fileExtension: String) throws -> URL {
        for attempt in 1...10_000 {
            let target = candidate(directory: directory, baseName: baseName, fileExtension: fileExtension, attempt: attempt)
            if renamex_np(temporary.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            var failure = errno
            if failure == ENOTSUP || failure == EINVAL {
                // exFAT/FAT/some SMB volumes lack RENAME_EXCL: reserve the name with O_EXCL, then replace our placeholder.
                let fd = open(target.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
                if fd >= 0 {
                    close(fd)
                    if rename(temporary.path, target.path) == 0 { return target }
                    failure = errno
                    unlink(target.path)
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

    /// Moves a finished file into `directory` under its own name, deduplicated. Copies when crossing volumes.
    public static func place(_ file: URL, directory: URL) throws -> URL {
        let ext = file.pathExtension
        let base = file.deletingPathExtension().lastPathComponent
        do {
            return try commit(file, directory: directory, baseName: base, fileExtension: ext)
        } catch let error as POSIXError where error.code == .EXDEV {
            let temporary = temporaryURL(in: directory, fileExtension: ext)
            try FileManager.default.copyItem(at: file, to: temporary)
            do {
                let placed = try commit(temporary, directory: directory, baseName: base, fileExtension: ext)
                try? FileManager.default.removeItem(at: file)
                return placed
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                throw error
            }
        }
    }

    public static func size(of url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
    }
}
