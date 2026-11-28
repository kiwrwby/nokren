import Foundation
import UniformTypeIdentifiers

/// One output of a finished job, checked against the disk now. A succeeded job stays succeeded when its
/// file is gone; this says whether the file can still be used and what it is.
public struct ResultFile: Sendable, Hashable, Identifiable {
    public enum Availability: Sendable, Hashable {
        case available
        /// Not at the recorded path, found through the bookmark taken when the job finished (renamed or moved).
        case moved
        /// Deleted, moved to the Trash, or moved where the bookmark can't follow.
        case missing
        /// The recorded path is on `/Volumes/<name>`, which isn't mounted.
        case volumeUnavailable(String)
        case noPermission
    }

    /// What the file is, judged from the file itself rather than from the job that made it.
    public enum Kind: Sendable, Hashable {
        case image, video, audio, pdf, text
        /// An Agent-Ready folder: `document.md` plus `manifest.json`.
        case documentPackage
        case folder, other
    }

    /// Where the job wrote it.
    public let recorded: URL
    /// Where it is now; differs from `recorded` only when `moved`.
    public let url: URL
    public let availability: Availability
    public let kind: Kind

    public var id: URL { recorded }
    public var isUsable: Bool { availability == .available || availability == .moved }

    public init(recorded: URL, url: URL, availability: Availability, kind: Kind) {
        self.recorded = recorded
        self.url = url
        self.availability = availability
        self.kind = kind
    }

    /// Blocking file system checks (stat, bookmark resolution): call off the main thread for many files.
    public static func inspect(_ recorded: URL, bookmark: Data? = nil) -> ResultFile {
        let state = availability(ofPath: recorded.path)
        if state == .missing, let bookmark, let found = resolve(bookmark), found.standardizedFileURL != recorded.standardizedFileURL {
            return ResultFile(recorded: recorded, url: found, availability: .moved, kind: kind(of: found))
        }
        return ResultFile(recorded: recorded, url: recorded, availability: state, kind: state == .available ? kind(of: recorded) : guessKind(recorded))
    }

    /// Small bookmark that follows renames and moves on the same volume. nil when the file can't be bookmarked.
    public static func bookmark(for url: URL) -> Data? {
        try? url.bookmarkData(options: [.minimalBookmark])
    }

    public static func availability(ofPath path: String) -> Availability {
        // access() follows symlinks, so a dangling link is missing.
        if access(path, F_OK) == 0 { return access(path, R_OK) == 0 ? .available : .noPermission }
        let failure = errno
        if failure == EACCES || failure == EPERM { return .noPermission }
        if let volume = unmountedVolume(path) { return .volumeUnavailable(volume) }
        return .missing
    }

    static func unmountedVolume(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return nil }
        let name = String(parts[1])
        return FileManager.default.fileExists(atPath: "/Volumes/\(name)") ? nil : name
    }

    /// Never mounts a volume or shows UI. A file found in a Trash counts as deleted.
    static func resolve(_ bookmark: Data) -> URL? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale),
              !isInTrash(url), access(url.path, R_OK) == 0
        else { return nil }
        return url
    }

    static func isInTrash(_ url: URL) -> Bool {
        url.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    static func kind(of url: URL) -> Kind {
        let target = url.resolvingSymlinksInPath()
        if (try? target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let fileManager = FileManager.default
            let isPackage = fileManager.fileExists(atPath: target.appending(path: "manifest.json").path)
                && fileManager.fileExists(atPath: target.appending(path: "document.md").path)
            return isPackage ? .documentPackage : .folder
        }
        let kind = kind(for: InputClassifier.kind(of: target), extension: target.pathExtension)
        // yt-dlp saves a linked PDF as "name.unknown_video": the bytes say what it is.
        return kind == .other && startsWithPDFMagic(target) ? .pdf : kind
    }

    static func startsWithPDFMagic(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 5)) == Data("%PDF-".utf8)
    }

    /// For a file that isn't there: the extension is all that's left, so the row can still show a fitting glyph.
    static func guessKind(_ url: URL) -> Kind {
        url.pathExtension.isEmpty ? .other : kind(for: InputClassifier.kind(of: url), extension: url.pathExtension)
    }

    private static let textExtensions: Set<String> = ["md", "markdown", "txt", "srt", "vtt", "json"]

    private static func kind(for fileKind: FileKind, extension ext: String) -> Kind {
        switch fileKind {
        case .image: return .image
        case .video: return .video
        case .audio: return .audio
        case .document: return .pdf
        case .other:
            if textExtensions.contains(ext.lowercased()) { return .text }
            return UTType(filenameExtension: ext)?.conforms(to: .text) == true ? .text : .other
        }
    }
}

/// A follow-up operation an existing engine can run on a result file. Derived from the file's kind only.
public enum ResultOperation: String, Sendable, CaseIterable, Identifiable {
    case convertImage
    /// Extract audio from a video, or convert an audio file to another audio format.
    case extractAudio
    case convertVideo
    case transcribe
    case convertToMarkdown

    public var id: String { rawValue }

    public static func available(for kind: ResultFile.Kind) -> [ResultOperation] {
        switch kind {
        case .image: [.convertImage]
        case .video: [.extractAudio, .convertVideo, .transcribe]
        case .audio: [.extractAudio, .transcribe]
        case .pdf: [.convertToMarkdown]
        case .text, .documentPackage, .folder, .other: []
        }
    }

    /// The usable files among `files` this operation accepts, in order, without duplicates.
    public func inputs(from files: [ResultFile]) -> [URL] {
        var seen = Set<URL>()
        return files.filter { $0.isUsable && Self.available(for: $0.kind).contains(self) }
            .map(\.url)
            .filter { seen.insert($0.standardizedFileURL).inserted }
    }
}
