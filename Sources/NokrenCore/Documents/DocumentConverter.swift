import Foundation
import PDFKit

/// The job-facing document pipeline: extract (or reuse the cached package for the same bytes, options
/// and engine version), then publish into the destination without replacing anything. The source PDF is
/// only read.
public struct DocumentConverter: Sendable {
    /// `~/Library/Caches/Nokren/documents/<key>/`, one complete package per key.
    public var cacheDirectory: URL

    public init(cacheDirectory: URL = DocumentCache.defaultDirectory) {
        self.cacheDirectory = cacheDirectory
    }

    public func run(_ request: DocumentConversionRequest, password: String? = nil,
                    progress: @escaping @Sendable (JobProgress) -> Void) async throws -> JobOutcome {
        // `cached.lease` is held until the return below: the copies read the package.
        let cached = try await packageWithLease(for: request.source, options: request.options, password: password, progress: progress)
        try Task.checkCancellation()
        progress(JobProgress(fraction: 0.98, phase: "Saving"))
        let fileManager = FileManager.default
        let destination = request.destinationDirectory
        let base = request.source.deletingPathExtension().lastPathComponent
        let output: URL
        do {
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
            if request.options.preset == .agent {
                let temporary = OutputFile.temporaryURL(in: destination, fileExtension: "")
                try fileManager.copyItem(at: cached.package, to: temporary)
                do {
                    output = try OutputFile.commit(temporary, directory: destination, baseName: "\(base) Markdown", fileExtension: "")
                } catch {
                    try? fileManager.removeItem(at: temporary)
                    throw error
                }
            } else {
                let temporary = OutputFile.temporaryURL(in: destination, fileExtension: "md")
                try fileManager.copyItem(at: cached.package.appending(path: "document.md"), to: temporary)
                do {
                    output = try OutputFile.commit(temporary, directory: destination, baseName: base, fileExtension: "md")
                } catch {
                    try? fileManager.removeItem(at: temporary)
                    throw error
                }
            }
        } catch {
            throw DocumentError.destinationUnavailable(destination.path)
        }
        let index = try Self.index(in: cached.package)
        return withExtendedLifetime(cached.lease) {
            JobOutcome(outputs: [output], inputBytes: index.source.bytes,
                       outputBytes: OutputFile.size(of: cached.package.appending(path: "document.md")),
                       notes: Self.notes(index))
        }
    }

    /// The cached package for this source and options, converting first when there is none. Use
    /// `packageWithLease` when reading the package's files afterwards: without the lease, cleanup in
    /// another process may remove the package at any moment.
    public func package(for source: URL, options: DocumentOptions, password: String? = nil,
                        progress: @escaping @Sendable (JobProgress) -> Void) async throws -> URL {
        try await packageWithLease(for: source, options: options, password: password, progress: progress).package
    }

    /// A package plus the shared lease that keeps cache cleanup (in any process) away from it. Hold
    /// `lease` for as long as the package's files are read.
    public struct CachedPackage {
        public let package: URL
        public let lease: DocumentCache.Lease
    }

    public func packageWithLease(for source: URL, options: DocumentOptions, password: String? = nil,
                                 progress: @escaping @Sendable (JobProgress) -> Void) async throws -> CachedPackage {
        let name = source.lastPathComponent
        progress(JobProgress(phase: "Hashing"))
        let hash: String
        do {
            hash = try DocumentPackage.sha256(file: source)
        } catch {
            throw DocumentError.unreadable(name)
        }
        let key = Self.cacheKey(sourceHash: hash, name: name, options: options)
        let target = cacheDirectory.appending(path: key, directoryHint: .isDirectory)
        let fileManager = FileManager.default
        // The lease comes before the existence check and lasts until the caller is done, so a cleanup
        // running alongside (the app while the CLI converts, or vice versa) can neither remove a package
        // between the check and the read nor evict one on its way in.
        guard (try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)) != nil else {
            throw DocumentError.destinationUnavailable(cacheDirectory.path)
        }
        DocumentCache.removeIfDamaged(key, in: cacheDirectory)
        guard let lease = try await DocumentCache.sharedLease(for: key, in: cacheDirectory) else {
            throw DocumentError.destinationUnavailable(cacheDirectory.path)
        }
        if fileManager.fileExists(atPath: target.appending(path: "manifest.json").path) {
            // The cache holds plaintext; an encrypted PDF must still be unlocked to read it. A source that
            // no longer opens can't prove it isn't locked: fail closed.
            guard let document = PDFDocument(url: source) else { throw DocumentError.unreadable(name) }
            if document.isLocked {
                guard let password else { throw DocumentError.passwordRequired(name) }
                guard document.unlock(withPassword: password) else { throw DocumentError.wrongPassword(name) }
            }
            // The folder's modification time is the least-recently-used marker for cleanup.
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
            return CachedPackage(package: target, lease: lease)
        }
        DocumentCache.removeLeftovers(in: cacheDirectory)
        // A failed or cancelled build leaves no lock file behind either.
        var built = false
        defer {
            if !built {
                lease.release()
                DocumentCache.removeLockIfUnused(key, in: cacheDirectory)
            }
        }

        // Figures are extracted into a scratch folder (bounded memory on image-heavy PDFs) and copied
        // into the package at write time; the folder goes away whatever the outcome.
        let assetsScratch = options.extractsImages
            ? FileManager.default.temporaryDirectory.appending(path: "nokren-assets-\(UUID().uuidString)", directoryHint: .isDirectory)
            : nil
        defer { if let assetsScratch { try? fileManager.removeItem(at: assetsScratch) } }
        let document = try await PDFExtractor(options: options).extract(source, password: password, writingAssetsTo: assetsScratch, progress: progress)
        try Task.checkCancellation()
        let bytes = OutputFile.size(of: source) ?? 0
        let info = DocumentPackage.Source(name: name, sha256: hash, bytes: bytes, pages: document.pageCount)
        // Built beside the final folder and renamed in one step: a cancelled or crashed run leaves no half package.
        let staging = cacheDirectory.appending(path: ".staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }
        try DocumentPackage.write(document, source: info, options: options, to: staging)
        if rename(staging.path, target.path) != 0, !fileManager.fileExists(atPath: target.appending(path: "manifest.json").path) {
            throw DocumentError.destinationUnavailable(cacheDirectory.path)
        }
        built = true
        return CachedPackage(package: target, lease: lease)
    }

    /// Same bytes, file name, options and engine version → same key, on any machine. The name is part of
    /// it because the package records it (`source.name`, the document.md header).
    static func cacheKey(sourceHash: String, name: String, options: DocumentOptions) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let optionsJSON = (try? encoder.encode(options)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return DocumentPackage.sha256(Data("\(sourceHash)|\(name)|\(optionsJSON)|\(DocumentPackage.engineVersion)".utf8))
    }

    public static func index(in package: URL) throws -> DocumentPackage.Index {
        try JSONDecoder().decode(DocumentPackage.Index.self, from: Data(contentsOf: package.appending(path: "index.json")))
    }

    /// Outcome notes: what the reader of the result must know, never more than a few lines.
    static func notes(_ index: DocumentPackage.Index) -> [String] {
        var notes: [String] = []
        let ocr = index.pages.filter { $0.source == .ocr }.map(\.page)
        let empty = index.pages.filter { $0.source == .empty }.map(\.page)
        if !ocr.isEmpty { notes.append("Read with OCR: \(pageList(ocr)).") }
        if !empty.isEmpty { notes.append("No text: \(pageList(empty)).") }
        let tables = index.warnings.filter { $0.message.hasPrefix("Table structure") }.compactMap(\.page)
        if !tables.isEmpty { notes.append("Tables detected on \(pageList(tables)); check them against the pages.") }
        let math = index.warnings.filter { $0.message.hasPrefix("Mathematical") }.compactMap(\.page)
        if !math.isEmpty { notes.append("Math kept as plain text on \(pageList(math)).") }
        if !index.assets.isEmpty { notes.append("\(index.assets.count) figures saved under assets/.") }
        notes.append("About \(index.documentTokens.formatted()) tokens in \(index.chunks.count) chunks.")
        return notes
    }

    static func pageList(_ pages: [Int]) -> String {
        var ranges: [String] = []
        var index = 0
        while index < pages.count {
            var end = index
            while end + 1 < pages.count, pages[end + 1] == pages[end] + 1 { end += 1 }
            ranges.append(end == index ? "\(pages[index])" : "\(pages[index])–\(pages[end])")
            index = end + 1
        }
        let shown = ranges.prefix(8).joined(separator: ", ")
        return (pages.count == 1 ? "page " : "pages ") + shown + (ranges.count > 8 ? " and \(ranges.count - 8) more" : "")
    }
}
