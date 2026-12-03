import Foundation
import PDFKit

public struct DocumentConverter: Sendable {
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

    /// Use `packageWithLease` when reading the files afterwards: without the lease, cleanup in another process may
    /// remove the package.
    public func package(for source: URL, options: DocumentOptions, password: String? = nil,
                        progress: @escaping @Sendable (JobProgress) -> Void) async throws -> URL {
        try await packageWithLease(for: source, options: options, password: password, progress: progress).package
    }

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
        // The lease comes before the existence check and lasts until the caller is done, so a concurrent cleanup
        // can't remove the package in between.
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
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
            return CachedPackage(package: target, lease: lease)
        }
        DocumentCache.removeLeftovers(in: cacheDirectory)
        var built = false
        defer {
            if !built {
                lease.release()
                DocumentCache.removeLockIfUnused(key, in: cacheDirectory)
            }
        }

        // A scratch folder keeps memory bounded on image-heavy PDFs.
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

    /// The name is part of the key because the package records it.
    static func cacheKey(sourceHash: String, name: String, options: DocumentOptions) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let optionsJSON = (try? encoder.encode(options)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return DocumentPackage.sha256(Data("\(sourceHash)|\(name)|\(optionsJSON)|\(DocumentPackage.engineVersion)".utf8))
    }

    public static func index(in package: URL) throws -> DocumentPackage.Index {
        try JSONDecoder().decode(DocumentPackage.Index.self, from: Data(contentsOf: package.appending(path: "index.json")))
    }

    static func notes(_ index: DocumentPackage.Index) -> [String] {
        var notes: [String] = []
        let ocr = index.pages.filter { $0.source == .ocr }.map(\.page)
        let empty = index.pages.filter { $0.source == .empty }.map(\.page)
        if !ocr.isEmpty { notes.append(String(localized: "Pages read with OCR: \(pageList(ocr)).")) }
        if !empty.isEmpty { notes.append(String(localized: "Pages without text: \(pageList(empty)).")) }
        let tables = index.warnings.filter { $0.message.hasPrefix("Table structure") }.compactMap(\.page)
        if !tables.isEmpty { notes.append(String(localized: "Pages with tables: \(pageList(tables)). Check the tables against the PDF.")) }
        let math = index.warnings.filter { $0.message.hasPrefix("Mathematical") }.compactMap(\.page)
        if !math.isEmpty { notes.append(String(localized: "Pages with math kept as plain text: \(pageList(math)).")) }
        if !index.assets.isEmpty { notes.append(String(localized: "\(index.assets.count) figures saved under assets/.")) }
        notes.append(String(localized: "About \(index.documentTokens.formatted()) tokens in \(index.chunks.count) chunks."))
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
        // Numbers only: the localized sentence around it names the pages.
        let shown = ranges.prefix(8).joined(separator: ", ")
        return ranges.count > 8 ? String(localized: "\(shown) and \(ranges.count - 8) more") : shown
    }
}
