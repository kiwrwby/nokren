import Foundation
import UniformTypeIdentifiers

public enum FileKind: String, Sendable, Codable {
    case image, video, audio, document, other
}

public enum InputClassifier {
    public static func links(in text: String) -> [URL] {
        scan(text).links
    }

    /// The web links in `text`, and the words that aren't links. Links differing only in tracking parameters count
    /// once; any other difference (a start time) is kept.
    public static func scan(_ text: String) -> (links: [URL], skipped: [String]) {
        var links: [URL] = []
        var skipped: [String] = []
        var seen = Set<String>()
        let cleaner = LinkCleaner()
        for token in text.split(whereSeparator: { $0.isWhitespace }) {
            let trimmed = token.trimmingCharacters(in: CharacterSet(charactersIn: "<>\"'()[],"))
            guard let url = link(trimmed) else {
                skipped.append(String(token))
                continue
            }
            if seen.insert(sameLinkKey(cleaner.clean(url.absoluteString).cleaned)).inserted { links.append(url) }
        }
        return (links, skipped)
    }

    private static func sameLinkKey(_ link: String) -> String {
        guard var parts = URLComponents(string: link), let host = parts.host?.lowercased() else { return link }
        parts.host = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        parts.scheme = "https"
        return parts.string ?? link
    }

    private static func link(_ text: String) -> URL? {
        guard let url = URL(string: text) else { return nil }
        guard let scheme = url.scheme?.lowercased() else { return schemeless(text) }
        guard scheme == "http" || scheme == "https", let host = url.host(), host.contains(".") else { return nil }
        return url
    }

    /// "youtube.com/watch?v=…" or "www.example.com" gets https. A bare "name.tld" doesn't: "README.md" and "notes.txt"
    /// are file names at least as often as sites. Nor does anything with a user name, port or backslash.
    private static func schemeless(_ text: String) -> URL? {
        guard !text.contains(where: { "@\\:".contains($0) }) else { return nil }
        let host = text.prefix { !"/?#".contains($0) }
        guard host.count < text.count || host.lowercased().hasPrefix("www.") else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let top = labels.last, top.count >= 2, top.allSatisfy(\.isLetter),
              labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }),
              let url = URL(string: "https://" + text), url.host() != nil
        else { return nil }
        return url
    }

    /// False when LaunchServices can't be reached (agent sandboxes such as Codex workspace-write deny its mach services):
    /// every extension then maps to a dynamic type and no file classifies as anything.
    public static var typeDatabaseAvailable: Bool { UTType(filenameExtension: "jpg")?.isDynamic == false }

    /// `url` itself, or every file in it and its subfolders in Finder's name order. Hidden files are skipped, and packages
    /// (a photo library) and symbolic links aren't opened.
    /// shortcut: subfolders stop being opened after `limit` items, so that dropping a disk doesn't hang the main actor;
    /// walk them in the background if real folders get that large.
    public static func files(at url: URL, limit: Int = 10_000) -> [URL] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .contentTypeKey]
        func isFolder(_ url: URL) -> Bool {
            guard let values = try? url.resourceValues(forKeys: keys) else { return false }
            return values.isDirectory == true && values.isPackage != true
        }
        guard isFolder(url) else { return [url] }
        var folders = [url]
        var files: [URL] = []
        var opened = 0
        while opened < folders.count, opened == 0 || files.count + folders.count < limit {
            let children = (try? FileManager.default.contentsOfDirectory(at: folders[opened], includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
            for child in children {
                if isFolder(child) { folders.append(child) } else { files.append(child) }
            }
            opened += 1
        }
        return files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    public static func kind(of file: URL) -> FileKind {
        let type = (try? file.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: file.pathExtension)
        guard let type else { return .other }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .pdf) { return .document }
        return .other
    }
}
