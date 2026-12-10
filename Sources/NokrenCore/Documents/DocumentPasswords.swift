import PDFKit
import Synchronization

/// Passwords of locked PDFs, in memory for the jobs that need them. They can't travel in the job's spec, which is written to
/// the history and to `unfinished.json`, so a job restarted after a relaunch asks again.
public final class DocumentPasswords: Sendable {
    private let passwords = Mutex<[URL: String]>([:])

    public init() {}

    public func add(_ password: String, for files: [URL]) {
        passwords.withLock { for file in files { $0[file] = password } }
    }

    public func password(for file: URL) -> String? {
        passwords.withLock { $0[file] }
    }

    public func removeAll() {
        passwords.withLock { $0 = [:] }
    }

    /// Those of `files` that can't be read without a password, or with `password`. Opens each file: off the main thread.
    @concurrent
    public static func locked(_ files: [URL], password: String? = nil) async -> [URL] {
        files.filter { file in
            guard let document = PDFDocument(url: file), document.isLocked else { return false }
            return password.map { !document.unlock(withPassword: $0) } ?? true
        }
    }
}
