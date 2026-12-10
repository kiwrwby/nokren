import Foundation

/// What the Share extension (ShareExtension/ShareViewController.swift) hands to the app through LaunchServices. Files
/// on disk arrive by path. Web links arrive in `.nokrenlinks` files. Content that was never a file, and files that live in
/// another app's container or temporary folder, arrive as copies in the extension's sandbox temporary folder
/// (`SharedStaging`): they stay there only until the running app adopts them, and results must not be written next to them.
public enum SharedItems {
    /// The extension's `NSTemporaryDirectory()`: its sandbox container under the real home, which CFFIXED_USER_HOME
    /// doesn't move.
    public static func extensionTemporaryDirectory(appIdentifier: String, home: URL = realHome) -> URL {
        home.appending(path: "Library/Containers/\(appIdentifier).Share/Data/tmp", directoryHint: .isDirectory)
    }

    public static var realHome: URL {
        guard let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir else { return .homeDirectory }
        return URL(filePath: String(cString: dir), directoryHint: .isDirectory)
    }

    public struct Adoption: Equatable, Sendable {
        public var inputs: [URL] = []
        /// Not passed on: link files that aren't valid, and copies that couldn't be moved out of the extension's folder, next
        /// to which results must not be written.
        public var failures: [Failure] = []
    }

    public struct Failure: Equatable, Sendable {
        public var name: String
        public var reason: String
    }

    /// False when `adopt` would return `urls` as they are.
    public static func needsAdoption(_ urls: [URL], temporary: URL) -> Bool {
        urls.contains { $0.isFileURL && (isLinkFile($0) || isInside(temporary, $0)) }
    }

    /// Link files become their links. Files inside `temporary` move to `destination` under a free name. Everything else
    /// passes through unchanged; a link file outside `temporary` is read but left alone. Blocking: off the main thread.
    /// Cancelling the task leaves what wasn't moved yet to the extension's cleanup.
    public static func adopt(_ urls: [URL], temporary: URL, destination: URL) -> Adoption {
        var adoption = Adoption()
        for url in urls {
            if Task.isCancelled { break }
            guard url.isFileURL, isLinkFile(url) || isInside(temporary, url) else {
                adoption.inputs.append(url)
                continue
            }
            do {
                guard isInside(temporary, url) else {
                    adoption.inputs += try links(in: url)
                    continue
                }
                adoption.inputs += try take(url, root: temporary, destination: destination)
            } catch is CancellationError {
                break
            } catch {
                adoption.failures.append(Failure(name: url.lastPathComponent, reason: error.localizedDescription))
            }
        }
        return adoption
    }

    /// The format the extension writes: `{"links": ["https://…", …]}`. One entry that isn't a web link, or more than the
    /// extension ever writes, and the file isn't the extension's: none of it is used.
    static func links(in file: URL) throws -> [URL] {
        // Opening a named pipe would otherwise wait for a writer.
        let descriptor = open(file.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: file.path]) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= SharedStaging.maxLinksFileSize,
              let data = try handle.read(upToCount: SharedStaging.maxLinksFileSize + 1), data.count <= SharedStaging.maxLinksFileSize,
              let list = try? JSONDecoder().decode(LinkList.self, from: data), 1...SharedStaging.maxLinks ~= list.links.count
        else { throw InvalidLinkFile() }
        return try list.links.map { link in
            guard let url = SharedStaging.link(link) else { throw InvalidLinkFile() }
            return url
        }
    }

    struct InvalidLinkFile: LocalizedError {
        var errorDescription: String? { String(localized: "This isn't a list of web links from Share › Nokren.") }
    }

    private struct LinkList: Decodable {
        let links: [String]
    }

    private static func isLinkFile(_ url: URL) -> Bool { url.pathExtension.lowercased() == SharedStaging.linksExtension }

    private static func isInside(_ root: URL, _ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/")
    }

    /// Only `<UUID>/<name>` as `SharedStaging` lays it out, and no symbolic links: through one, a file from anywhere in
    /// the home folder would be moved to `destination`.
    private static func take(_ url: URL, root: URL, destination: URL) throws -> [URL] {
        let url = url.standardizedFileURL
        let folder = url.deletingLastPathComponent()
        guard SharedStaging.isItemFolder(folder.lastPathComponent), folder.deletingLastPathComponent().path == root.standardizedFileURL.path,
              let lock = SharedStaging.hold(folder, LOCK_SH)
        else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]) }
        defer { close(lock) }
        var info = stat()
        guard fstatat(lock, url.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0, [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT)
        else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]) }
        // Removes the folder only once it is empty.
        defer { rmdir(folder.path) }
        if isLinkFile(url) {
            defer { unlinkat(lock, url.lastPathComponent, 0) }
            return try links(in: url)
        }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        return [try OutputFile.place(url, directory: destination)]
    }
}
