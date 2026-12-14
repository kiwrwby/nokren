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
            if try claim(temporary, as: target) { return target }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// Renames `temporary` to `target` unless something already has that name: false then, nothing replaced.
    static func claim(_ temporary: URL, as target: URL) throws -> Bool {
        if renamex_np(temporary.path, target.path, UInt32(RENAME_EXCL)) == 0 { return true }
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
                if rename(temporary.path, target.path) == 0 { return true }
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
        return false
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

    /// Moves files that belong together (a video and its subtitles, all named `stem` + something) into `directory`
    /// under one shared suffix: "Clip 2.mp4" comes with "Clip 2.en.vtt", never "Clip.en 2.vtt". When any of the names
    /// is taken, the whole group moves on to the next number. All or none: on an error nothing of the group is left in
    /// `directory`. Returns the new URLs in the order of `files`.
    public static func placeGroup(_ files: [URL], stem: String, directory: URL) throws -> [URL] {
        precondition(files.allSatisfy { $0.lastPathComponent.hasPrefix(stem) })
        let staging = try TemporaryFolder(in: directory)
        defer { staging.remove() }
        // First onto the destination's volume, so the shared-name step below is plain renames that can be undone.
        var local: [URL] = []
        for file in files {
            let target = staging.url.appending(path: file.lastPathComponent)
            if rename(file.path, target.path) != 0 {
                guard errno == EXDEV else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO, userInfo: [NSFilePathErrorKey: file.path])
                }
                try FileCopy.copy(file, to: target)
                guard let original = FileCopy.tally(file.path), FileCopy.tally(target.path) == original else {
                    throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
                }
                try? FileManager.default.removeItem(at: file)
            }
            local.append(target)
        }
        for attempt in 1...10_000 {
            let suffix = attempt == 1 ? "" : " \(attempt)"
            var placed: [(from: URL, to: URL)] = []
            // This attempt's files go back to staging: they are ours, just renamed, and their staging names are free.
            func putBack() throws {
                for entry in placed.reversed() where rename(entry.to.path, entry.from.path) != 0 {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO, userInfo: [NSFilePathErrorKey: entry.to.path])
                }
            }
            for file in local {
                let target = directory.appending(path: stem + suffix + file.lastPathComponent.dropFirst(stem.count))
                let claimed: Bool
                do {
                    claimed = try claim(file, as: target)
                } catch {
                    // All or none: a group that can't be finished leaves nothing of itself behind.
                    try? putBack()
                    throw error
                }
                guard claimed else { break }
                placed.append((file, target))
            }
            if placed.count == local.count { return placed.map(\.to) }
            try putBack()
        }
        throw CocoaError(.fileWriteFileExists)
    }

    public static func size(of url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
    }
}
