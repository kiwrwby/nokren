import AppKit
import ImageIO
import Synchronization
import UniformTypeIdentifiers

/// Where the Share extension puts what it can't hand over by path: `<UUID>/<name>` in its sandbox temporary folder, until
/// `SharedItems.adopt` in the app takes it. Compiled into the extension and into NokrenCore, which uses the layout, the
/// limits and the locks.
///
/// Whoever uses an item folder holds a shared flock on it. `removeStale` deletes only folders of that layout that are a day
/// old and that nobody holds.
final class SharedStaging: Sendable {
    static let linksExtension = "nokrenlinks"
    /// For one link file; the extension splits longer lists.
    static let maxLinks = 100
    static let maxLinkLength = 8192
    static let maxLinksFileSize = 1 << 20
    /// An archived NSImage is decoded here, so its size is bounded; encoded images are only copied.
    static let maxArchiveBytes = 256 << 20
    static let maxArchivePixels = 150_000_000.0

    private struct State {
        var isCancelled = false
        var folders: [(url: URL, lock: Int32)] = []
    }

    private let root: URL
    private let state = Mutex(State())

    init(root: URL = FileManager.default.temporaryDirectory) {
        self.root = root
    }

    deinit {
        for folder in state.withLock({ $0.folders }) { close(folder.lock) }
    }

    // MARK: Items

    func copy(_ file: URL, named name: String) throws -> URL {
        try stage(name) { try FileCopy.copy(file.resolvingSymlinksInPath(), to: $0) { self.isCancelled } }
    }

    func write(_ data: Data, named name: String) throws -> URL {
        try stage(name) { try data.write(to: $0) }
    }

    /// `links` in as many files as the limits need; strings that aren't web links are left out.
    func writeLinks(_ links: [String], named name: String) throws -> [URL] {
        let links = links.filter { Self.link($0) != nil }
        return try stride(from: 0, to: links.count, by: Self.maxLinks).map { start in
            let part = Array(links[start..<min(start + Self.maxLinks, links.count)])
            return try write(JSONSerialization.data(withJSONObject: ["links": part], options: .withoutEscapingSlashes), named: "\(name).\(Self.linksExtension)")
        }
    }

    /// AppKit apps share an image object as an archived NSImage. nil when `archive` isn't one or is too large to decode.
    func writePNG(fromArchive archive: Data, named name: String) throws -> URL? {
        guard let image = Self.image(fromArchive: archive) else { return nil }
        return try stage(name) { target in
            guard let destination = CGImageDestinationCreateWithURL(target as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    /// Stops copies and removes everything staged.
    func cancel() {
        let folders = state.withLock { state in
            state.isCancelled = true
            defer { state.folders = [] }
            return state.folders
        }
        for folder in folders {
            try? FileManager.default.removeItem(at: folder.url)
            close(folder.lock)
        }
    }

    private var isCancelled: Bool { state.withLock { $0.isCancelled } }

    /// Each item gets a folder of its own, so names never collide. A failed or stopped one leaves nothing.
    private func stage(_ name: String, _ fill: (URL) throws -> Void) throws -> URL {
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            guard let lock = Self.hold(folder, LOCK_SH) else { throw CocoaError(.fileWriteUnknown) }
            let isCancelled = state.withLock { state in
                if !state.isCancelled { state.folders.append((folder, lock)) }
                return state.isCancelled
            }
            guard !isCancelled else {
                close(lock)
                throw CancellationError()
            }
            let target = folder.appending(path: name, directoryHint: .notDirectory)
            try fill(target)
            if self.isCancelled { throw CancellationError() }
            return target
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    // MARK: Folders

    /// A descriptor of `folder` that holds the lock until it is closed; nil when another process's lock is in the way, or
    /// `folder` is a symbolic link or no folder at all.
    static func hold(_ folder: URL, _ operation: Int32) -> Int32? {
        let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        if flock(descriptor, operation | LOCK_NB) == 0 { return descriptor }
        close(descriptor)
        return nil
    }

    static func isItemFolder(_ name: String) -> Bool { UUID(uuidString: name)?.uuidString == name }

    /// Items the app never took: it failed to start, or the hand-over failed.
    static func removeStale(in root: URL = FileManager.default.temporaryDirectory, now: Date = .now) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where isItemFolder(name) {
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            guard let lock = hold(folder, LOCK_EX) else { continue }
            defer { close(lock) }
            var info = stat()
            guard fstat(lock, &info) == 0, TimeInterval(info.st_birthtimespec.tv_sec) < now.timeIntervalSince1970 - 24 * 60 * 60 else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: Content from other apps

    /// `suggested` as a file name with the extension of `type`: one path component, visible, and short enough for a
    /// number to be added when the name is taken.
    static func fileName(_ suggested: String, type: UTType, fallback: String) -> String {
        func clean(_ text: String) -> String {
            let scalars = text.unicodeScalars.map { scalar -> Character in
                // Not CharacterSet.controlCharacters: it has the joiners inside emoji.
                scalar.properties.generalCategory == .control || CharacterSet.newlines.contains(scalar) ? " " : "/:".unicodeScalars.contains(scalar) ? "-" : Character(scalar)
            }
            return String(scalars).trimmingCharacters(in: .whitespaces).replacing(/^[.\s]+/, with: "")
        }
        var stem = clean(suggested)
        // "Photo.heic" loses its extension, "Version 1.2" doesn't.
        if let known = UTType(filenameExtension: (stem as NSString).pathExtension), !known.isDynamic { stem = (stem as NSString).deletingPathExtension }
        if stem.isEmpty { stem = clean(fallback) }
        while stem.utf8.count > 200 { stem.removeLast() }
        return type.preferredFilenameExtension.map { "\(stem).\($0)" } ?? stem
    }

    /// nil unless `text` is exactly one web link Nokren can open.
    static func link(_ text: String) -> URL? {
        guard text.utf8.count <= maxLinkLength, !text.contains(where: \.isWhitespace), let url = URL(string: text, encodingInvalidCharacters: false),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host()?.contains(".") == true
        else { return nil }
        return url
    }

    static func image(fromArchive archive: Data) -> CGImage? {
        guard archive.count <= maxArchiveBytes, let image = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSImage.self, from: archive) else { return nil }
        func fits(_ width: Double, _ height: Double) -> Bool { width >= 1 && height >= 1 && width * height <= maxArchivePixels }
        let bitmaps = image.representations.compactMap { $0 as? NSBitmapImageRep }
        guard bitmaps.allSatisfy({ fits(Double($0.pixelsWide), Double($0.pixelsHigh)) }) else { return nil }
        if let largest = bitmaps.max(by: { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }) { return largest.cgImage }
        // A drawing (PDF, SVG, symbol) has only a size in points and may be rendered at twice that.
        guard fits(image.size.width * 2, image.size.height * 2) else { return nil }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}
