import Foundation

/// What the Share extension (ShareExtension/ShareViewController.swift) hands to the app through LaunchServices. Files
/// on disk arrive by path. Web links arrive in one `.nokrenlinks` file. Content that was never a file, and files that
/// live in another app's container or temporary folder, arrive as copies in the extension's sandbox temporary folder:
/// they stay there only until the running app adopts them, and results must not be written next to them.
public enum SharedItems {
    public static let linksExtension = "nokrenlinks"
    /// A link list is a few hundred bytes; anything larger isn't one.
    static let maxLinksFileSize = 1 << 20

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
        /// Copies that couldn't be moved out of the extension's folder; they are not passed on, because results would be
        /// written into a folder the extension clears.
        public var failed: [URL] = []
    }

    /// Link files become their links. Files inside `temporary` move to `destination` under a free name. Everything
    /// else passes through unchanged; a link file outside `temporary` is read but left alone.
    public static func adopt(_ urls: [URL], temporary: URL, destination: URL) -> Adoption {
        let root = temporary.standardizedFileURL.path + "/"
        var adoption = Adoption()
        for url in urls {
            guard url.isFileURL else {
                adoption.inputs.append(url)
                continue
            }
            let owned = url.standardizedFileURL.path.hasPrefix(root)
            if url.pathExtension.lowercased() == linksExtension {
                adoption.inputs += links(in: url)
                if owned {
                    try? FileManager.default.removeItem(at: url)
                    removeIfEmpty(url.deletingLastPathComponent(), root: root)
                }
                continue
            }
            guard owned else {
                adoption.inputs.append(url)
                continue
            }
            do {
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
                adoption.inputs.append(try OutputFile.place(url, directory: destination))
                removeIfEmpty(url.deletingLastPathComponent(), root: root)
            } catch {
                adoption.failed.append(url)
            }
        }
        return adoption
    }

    /// The format the extension writes: `{"links": ["https://…", …]}`. Only http and https links survive.
    public static func links(in file: URL) -> [URL] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxLinksFileSize + 1), data.count <= maxLinksFileSize,
              let list = try? JSONDecoder().decode(LinkList.self, from: data)
        else { return [] }
        return InputClassifier.links(in: list.links.joined(separator: " "))
    }

    private struct LinkList: Decodable {
        let links: [String]
    }

    /// The extension puts each item in a folder of its own; once the item is gone, so is the folder.
    private static func removeIfEmpty(_ folder: URL, root: String) {
        guard folder.standardizedFileURL.path.hasPrefix(root),
              (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true
        else { return }
        try? FileManager.default.removeItem(at: folder)
    }
}
