import Foundation
import UniformTypeIdentifiers

/// A succeeded job stays succeeded when its file is gone; this says whether the file can still be used.
public struct ResultFile: Sendable, Hashable, Identifiable {
    public enum Availability: Sendable, Hashable {
        case available
        case moved
        case missing
        case volumeUnavailable(String)
        case noPermission
    }

    public enum Kind: Sendable, Hashable {
        case image, video, audio, pdf, text
        case documentPackage
        case folder, other
    }

    public let recorded: URL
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

/// A source that was there when the job was queued (or a preset's intermediate file) and isn't now. The engines would
/// call it unreadable. Permission is left to them: macOS asks for access to a protected folder when a file is opened.
public struct SourceUnavailable: LocalizedError {
    public let errorDescription: String?

    init?(_ source: URL) {
        let availability = ResultFile.availability(ofPath: source.path)
        guard [.available, .noPermission].contains(availability) == false else { return nil }
        errorDescription = ResultFile.describe(source, availability)
    }
}

extension ResultFile {
    public static func describe(_ file: URL, _ availability: Availability) -> String {
        let name = file.lastPathComponent
        return switch availability {
        case .available, .moved: String(localized: "“\(name)” is available.")
        case .missing: String(localized: "“\(name)” is no longer at \(file.deletingLastPathComponent().path). It was moved, renamed or deleted.")
        case .volumeUnavailable(let volume): String(localized: "“\(name)” is on “\(volume)”, which isn't connected.")
        case .noPermission: String(localized: "Nokren doesn't have permission to read “\(name)”.")
        }
    }
}

public enum ResultOperation: String, Sendable, CaseIterable, Identifiable {
    case convertImage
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

    public func inputs(from files: [ResultFile]) -> [URL] {
        var seen = Set<URL>()
        return files.filter { $0.isUsable && Self.available(for: $0.kind).contains(self) }
            .map(\.url)
            .filter { seen.insert($0.standardizedFileURL).inserted }
    }
}
