import Foundation
import UniformTypeIdentifiers

public enum FileKind: String, Sendable, Codable {
    case image, video, audio, document, other
}

public enum InputClassifier {
    public static func links(in text: String) -> [URL] {
        scan(text).links
    }

    /// The web links in `text`, and the words that aren't one so a caller can say what it will skip. A link repeated
    /// with only tracking parameters changed counts once; anything else that differs (a start time) is kept.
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

    /// "www." and the case of the host don't make a different page in practice; the scheme is left to http(s).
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
