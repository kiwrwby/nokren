import Darwin
import Foundation

public struct AccessError: Error, Equatable, CustomStringConvertible {
    public var message: String
    public var description: String { message }
    init(_ message: String) { self.message = message }
}

/// Which files the MCP tools may read and where they may write. The client launching the server is
/// trusted to choose the roots; the requests that follow are not (a prompt-injected agent sends them).
///
/// - Roots are folders given with `--root`, or the folder the server was started in. `/` is never a
///   root, nor the home folder unless named explicitly.
/// - Every path is resolved with realpath(3), symlinks included, and must land inside a root. A link
///   inside a root that points elsewhere is refused.
/// - Inside any root, credential and app-data locations stay closed: `~/Library` (except iCloud Drive),
///   top-level hidden folders in the home folder (`~/.ssh`, `~/.aws`, …) and system folders.
/// - Output folders that don't exist are created inside a root, one component at a time, never through `..`.
public struct AccessPolicy: Sendable {
    public let roots: [String]
    let home: String

    static let maxPathBytes = 4096

    public init(roots: [String], home: String = NSHomeDirectory()) throws(AccessError) {
        let realHome = Self.realPath(home) ?? home
        self.home = realHome
        var resolved: [String] = []
        for root in roots {
            guard let real = Self.realPath(Self.expandTilde(root, home: realHome)), Self.isDirectory(real) else {
                throw AccessError("Root \(root) isn't an existing folder.")
            }
            guard real != "/" else { throw AccessError("/ can't be a root: name the folders agents may use.") }
            if Self.isDenied(real, home: realHome) || Self.isDenied(real + "/", home: realHome) {
                throw AccessError("Root \(root) is inside a protected location (\(real)).")
            }
            if !resolved.contains(real) { resolved.append(real) }
        }
        guard !resolved.isEmpty else { throw AccessError("No root folder given.") }
        self.roots = resolved
    }

    /// `--root` arguments if any, otherwise the launch folder, which must not be `/` or the home folder.
    public static func forLaunch(roots arguments: [String], currentDirectory: String, home: String = NSHomeDirectory()) throws(AccessError) -> AccessPolicy {
        if !arguments.isEmpty { return try AccessPolicy(roots: arguments, home: home) }
        let real = realPath(currentDirectory) ?? currentDirectory
        if real == "/" || real == (realPath(home) ?? home) {
            throw AccessError("Started in \(real), which is too broad to share with an agent. Start the server from a project folder or pass --root DIR.")
        }
        return try AccessPolicy(roots: [currentDirectory], home: home)
    }

    /// An existing regular file inside a root, at most `maxBytes` long.
    public func source(_ raw: String, maxBytes: Int64) throws(AccessError) -> URL {
        let real = try resolveExisting(raw)
        var info = stat()
        guard stat(real, &info) == 0 else { throw AccessError("\(raw) doesn't exist.") }
        guard info.st_mode & S_IFMT == S_IFREG else { throw AccessError("\(raw) isn't a regular file.") }
        guard Int64(info.st_size) <= maxBytes else {
            throw AccessError("\(raw) is larger than the \(ByteCountFormatter.string(fromByteCount: maxBytes, countStyle: .file)) limit for this tool.")
        }
        return URL(filePath: real)
    }

    /// A folder inside a root to write into, created if missing. nil means `fallback`.
    public func outputDirectory(_ raw: String?, fallback: URL) throws(AccessError) -> URL {
        guard let raw else { return fallback }
        let absolute = try absolutePath(raw)
        if let real = Self.realPath(absolute) {
            try check(real, shownAs: raw)
            guard Self.isDirectory(real) else { throw AccessError("\(raw) exists and isn't a folder.") }
            return URL(filePath: real, directoryHint: .isDirectory)
        }
        // Walk up to the nearest existing folder; everything below it is created here.
        var components = absolute.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var missing: [String] = []
        var base: String?
        while !components.isEmpty {
            missing.insert(components.removeLast(), at: 0)
            if let real = Self.realPath("/" + components.joined(separator: "/")) {
                base = real
                break
            }
        }
        guard let base, Self.isDirectory(base) else { throw AccessError("\(raw) can't be created: its parent isn't a folder.") }
        guard !missing.contains(where: { $0 == ".." || $0 == "." }) else {
            throw AccessError("\(raw): use a path without . or .. for a folder that doesn't exist yet.")
        }
        var path = base == "/" ? "" : base
        try check(base, shownAs: raw)
        for component in missing {
            path += "/" + component
            try check(path, shownAs: raw)
            if mkdir(path, 0o755) != 0, errno != EEXIST {
                throw AccessError("Couldn't create \(path): \(String(cString: strerror(errno))).")
            }
            // Something may have appeared there between the checks: it must be a real folder, not a link.
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                throw AccessError("\(path) isn't a folder.")
            }
        }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    func resolveExisting(_ raw: String) throws(AccessError) -> String {
        let absolute = try absolutePath(raw)
        guard let real = Self.realPath(absolute) else { throw AccessError("\(raw) doesn't exist.") }
        try check(real, shownAs: raw)
        return real
    }

    /// Relative paths are relative to the first root; `~` is the home folder.
    func absolutePath(_ raw: String) throws(AccessError) -> String {
        guard !raw.isEmpty else { throw AccessError("The path is empty.") }
        guard raw.utf8.count <= Self.maxPathBytes, !raw.contains("\0") else { throw AccessError("That path is too long or malformed.") }
        let expanded = Self.expandTilde(raw, home: home)
        return expanded.hasPrefix("/") ? expanded : roots[0] + "/" + expanded
    }

    func check(_ real: String, shownAs raw: String) throws(AccessError) {
        guard roots.contains(where: { real == $0 || real.hasPrefix($0 == "/" ? "/" : $0 + "/") }) else {
            throw AccessError("\(raw) is outside the folders this server may use (\(roots.joined(separator: ", "))).")
        }
        guard !Self.isDenied(real, home: home) else {
            throw AccessError("\(raw) is in a protected location this server never reads or writes.")
        }
    }

    static func isDenied(_ real: String, home: String) -> Bool {
        let library = home + "/Library/"
        if real.hasPrefix(library) || real == home + "/Library" {
            return !(real.hasPrefix(library + "Mobile Documents/") || real == library + "Mobile Documents")
        }
        if real.hasPrefix(home + "/.") { return true }
        let system = ["/System", "/usr", "/bin", "/sbin", "/dev", "/private/etc", "/private/var/db", "/Library/Keychains"]
        return system.contains { real == $0 || real.hasPrefix($0 + "/") }
    }

    static func expandTilde(_ path: String, home: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + path.dropFirst() }
        return path
    }

    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func isDirectory(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }
}
