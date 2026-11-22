import Foundation
import UniformTypeIdentifiers

public enum FileKind: String, Sendable, Codable {
    case image, video, audio, document, other
}

/// Decides what the user handed us: links to download or local files to process.
public enum InputClassifier {
    /// Extracts http(s) links from pasted text, one per whitespace-separated token, de-duplicated in order.
    public static func links(in text: String) -> [URL] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0.isWhitespace }).compactMap { token in
            let trimmed = token.trimmingCharacters(in: CharacterSet(charactersIn: "<>\"'()[],"))
            guard let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host(), host.contains("."),
                  seen.insert(url.absoluteString).inserted
            else { return nil }
            return url
        }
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
