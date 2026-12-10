import Darwin
import Foundation

/// A held flock on a file. The kernel drops it when its last holder exits, however that happens, so a lock that can be
/// taken proves its owner is gone; a process ID couldn't, since they are reused. flock conflicts between separate
/// opens, so it also guards the app, the CLI and the MCP server against each other.
public final class FileLease: @unchecked Sendable {
    private(set) var descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    /// nil when someone else holds the lock, or the file can't be opened. Owners unlink a lock file they are done with,
    /// so a lock counts only if the path still names the inode that was locked.
    static func acquire(_ path: String, _ operation: Int32 = LOCK_EX) -> FileLease? {
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o644)
        guard descriptor >= 0 else { return nil }
        var held = stat()
        var current = stat()
        if flock(descriptor, operation | LOCK_NB) == 0, fstat(descriptor, &held) == 0, lstat(path, &current) == 0,
           held.st_dev == current.st_dev, held.st_ino == current.st_ino {
            return FileLease(descriptor: descriptor)
        }
        close(descriptor)
        return nil
    }

    /// A child started with this as its standard input shares the lock: while an ffmpeg that outlived a killed Nokren
    /// is still writing, its files count as in use.
    var standardInput: FileHandle { FileHandle(fileDescriptor: descriptor, closeOnDealloc: false) }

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
