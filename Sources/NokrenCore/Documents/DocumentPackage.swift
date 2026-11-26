import CryptoKit
import Foundation

/// Rough token count without a tokenizer at runtime. Calibrated against a byte-level BPE tokenizer
/// (see docs/architecture.md, Documents): Latin text ≈ 3.5 characters per token, Cyrillic ≈ 2.4,
/// digits and punctuation ≈ 1.5. Within ±15% on the measured manuals; it sizes chunks, it isn't a bill.
public enum TokenEstimate {
    public static func count(_ text: String) -> Int {
        var latin = 0, cyrillic = 0, other = 0
        for scalar in text.unicodeScalars where !scalar.properties.isWhitespace {
            switch scalar.value {
            case 0x41...0x5A, 0x61...0x7A: latin += 1
            case 0x400...0x4FF: cyrillic += 1
            default: other += 1
            }
        }
        let words = text.split(whereSeparator: \.isWhitespace).count
        return Int((Double(latin) / 3.5 + Double(cyrillic) / 2.4 + Double(other) / 1.5 + Double(words) * 0.1).rounded(.up))
    }
}

/// The on-disk result of a conversion: `document.md`, `index.json`, `manifest.json`, `chunks/*.md`.
/// Byte-for-byte deterministic for the same source, options and engine version (no timestamps).
public struct DocumentPackage: Sendable {
    public struct Source: Codable, Sendable, Equatable {
        public var name: String
        public var sha256: String
        public var bytes: Int64
        public var pages: Int
    }

    public struct Chunk: Codable, Sendable, Equatable {
        public var id: String
        public var file: String
        public var title: String
        /// Heading trail from the top level down to this chunk's section.
        public var path: [String]
        /// First and last source page the chunk covers.
        public var pages: [Int]
        public var tokens: Int
        public var characters: Int
    }

    public struct Section: Codable, Sendable, Equatable {
        public var id: String
        public var title: String
        public var level: Int
        public var page: Int
        public var chunk: String
        /// Which occurrence of this exact heading line in document.md this is (1-based): manuals repeat
        /// titles like "Example".
        public var occurrence: Int
    }

    public struct PageEntry: Codable, Sendable, Equatable {
        public var page: Int
        public var source: ExtractedDocument.PageSource
        /// Chunk holding the page's first block; nil for pages with no text.
        public var chunk: String?
    }

    public struct Index: Codable, Sendable, Equatable {
        public var schema = "nokren.document-index/1"
        public var source: Source
        public var title: String?
        public var metadata: [String: String]
        public var tokenEstimate: String = "TokenEstimate: characters per token by script, calibrated on a byte-level BPE (GPT-2 family); ±15%"
        public var documentTokens: Int
        public var pages: [PageEntry]
        public var outline: [DocumentOutlineEntry]
        public var sections: [Section]
        public var chunks: [Chunk]
        /// Extracted figures, one entry per file (repeated placements share a file). Empty unless the
        /// package was built with image extraction.
        public var assets: [DocumentAsset]
        public var links: [DocumentLink]
        public var warnings: [DocumentWarning]
    }

    public struct Manifest: Codable, Sendable, Equatable {
        public struct Output: Codable, Sendable, Equatable {
            public var path: String
            public var bytes: Int
            public var sha256: String
        }
        public var schema = "nokren.document-manifest/1"
        public var engine: String
        public var engineVersion: String
        public var source: Source
        public var options: DocumentOptions
        public var ocrPages: [Int]
        public var warningCount: Int
        public var outputs: [Output]
    }

    public static let engineName = "nokren-documents"
    /// Bump when output for the same input changes; it is part of the cache key.
    public static let engineVersion = "4"

    // MARK: Rendering

    /// `assetPrefix` widens asset paths for chunks, which sit one level deeper than document.md
    /// ("assets/x" there, "../assets/x" inside chunks/).
    static func markdown(_ blocks: ArraySlice<DocumentBlock>, pageMarkers: Bool, firstPage: Int? = nil, assetPrefix: String = "") -> String {
        var out: [String] = []
        var page = firstPage.map { $0 - 1 } ?? 0
        var previous: DocumentBlock.Kind?
        for block in blocks {
            if pageMarkers, block.page != page {
                // Pages without any block still get their marker, so page numbers never shift.
                for missing in (page + 1)...block.page {
                    out.append("\n<!-- page \(missing) -->\n")
                }
                page = block.page
                previous = nil
            }
            let line: String
            switch block.kind {
            case .heading: line = String(repeating: "#", count: block.level ?? 2) + " " + block.text
            case .paragraph, .table: line = block.text
            case .listItem: line = block.ordered == true ? block.text : "- " + block.text
            case .image: line = "![Figure on page \(block.page)](\(assetPrefix)\(block.text))"
            }
            let tight = previous == .listItem && block.kind == .listItem
            out.append((tight ? "" : "\n") + line + "\n")
            previous = block.kind
        }
        return out.joined().trimmingCharacters(in: .newlines) + "\n"
    }

    static func documentMarkdown(_ document: ExtractedDocument, source: Source) -> String {
        var header = "<!-- source: \(commentSafe(source.name)) · \(source.pages) pages · sha256 \(source.sha256.prefix(16)) -->\n"
        if let title = document.title { header += "<!-- title: \(commentSafe(title)) -->\n" }
        var body = markdown(document.blocks[...], pageMarkers: true)
        // Trailing pages without text still get markers.
        let lastPage = document.blocks.last?.page ?? 0
        if lastPage < document.pageCount {
            body += (lastPage + 1...document.pageCount).map { "\n<!-- page \($0) -->\n" }.joined()
        }
        return header + "\n" + body
    }

    // MARK: Chunks and sections

    static func chunks(_ document: ExtractedDocument, targetTokens: Int) -> (chunks: [(Chunk, String)], sections: [Section], pageChunks: [Int: String]) {
        let headingLevels = document.blocks.compactMap { $0.kind == .heading ? $0.level : nil }
        // New chunk at the two top heading levels present; deeper headings stay inside their chunk.
        let splitLevel = (headingLevels.min() ?? 1) + 1
        var result: [(Chunk, String)] = []
        var sections: [Section] = []
        var pageChunks: [Int: String] = [:]
        var trail: [(level: Int, title: String)] = []
        var headingCounts: [String: Int] = [:]
        var start = 0
        var tokens = 0

        func id(_ number: Int) -> String { String(format: "c%04d", number) }
        func close(_ end: Int) {
            guard end > start else { return }
            let blocks = document.blocks[start..<end]
            let chunkID = id(result.count + 1)
            let text = markdown(blocks, pageMarkers: true, firstPage: blocks.first!.page, assetPrefix: "../")
            // No heading at all: name the chunk by how it starts, marked as an excerpt.
            let opening = blocks.first.map { String($0.text.prefix(60)) + ($0.text.count > 60 ? "…" : "") } ?? "Untitled"
            let title = blocks.first(where: { $0.kind == .heading })?.text ?? trail.last?.title ?? "“\(opening)”"
            let path = trail.map(\.title)
            let chunk = Chunk(id: chunkID, file: "chunks/\(chunkID).md", title: title, path: path,
                              pages: [blocks.first!.page, blocks.last!.page],
                              tokens: TokenEstimate.count(text), characters: text.count)
            let header = "<!-- chunk \(chunkID) · pages \(chunk.pages[0])–\(chunk.pages[1])" + (path.isEmpty ? "" : " · " + commentSafe(path.joined(separator: " › "))) + " -->\n\n"
            result.append((chunk, header + text))
            for block in blocks where pageChunks[block.page] == nil { pageChunks[block.page] = chunkID }
            start = end
            tokens = 0
        }

        for (index, block) in document.blocks.enumerated() {
            let blockTokens = TokenEstimate.count(block.text)
            if block.kind == .heading, let level = block.level {
                if level <= splitLevel { close(index) }
                trail.removeAll { $0.level >= level }
                trail.append((level, block.text))
            } else if tokens + blockTokens > targetTokens, tokens > 0 {
                close(index)
            }
            if block.kind == .heading, let level = block.level {
                let line = String(repeating: "#", count: level) + " " + block.text
                headingCounts[line, default: 0] += 1
                sections.append(Section(id: String(format: "s%04d", sections.count + 1), title: block.text, level: level,
                                        page: block.page, chunk: id(result.count + 1), occurrence: headingCounts[line]!))
            }
            tokens += blockTokens
        }
        close(document.blocks.count)
        return (result, sections, pageChunks)
    }

    // MARK: Writing

    /// Writes the full package into `directory` (which must exist and be empty). Figure files are
    /// copied from the extraction scratch folder; their hashes were computed when they were written.
    static func write(_ document: ExtractedDocument, source: Source, options: DocumentOptions, to directory: URL) throws {
        let fileManager = FileManager.default
        var files: [(String, Data)] = []
        let documentText = documentMarkdown(document, source: source)
        files.append(("document.md", Data(documentText.utf8)))
        let split = chunks(document, targetTokens: options.chunkTokens)
        for (chunk, text) in split.chunks { files.append((chunk.file, Data(text.utf8))) }

        let index = Index(
            source: source, title: document.title, metadata: document.metadata,
            documentTokens: TokenEstimate.count(documentText),
            pages: (1...max(document.pageCount, 1)).prefix(document.pageCount).map {
                PageEntry(page: $0, source: document.pageSources[$0 - 1], chunk: split.pageChunks[$0])
            },
            outline: document.outline, sections: split.sections, chunks: split.chunks.map(\.0),
            assets: document.assets,
            links: document.links, warnings: document.warnings
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        files.append(("index.json", try encoder.encode(index)))

        try fileManager.createDirectory(at: directory.appending(path: "chunks"), withIntermediateDirectories: true)
        for (path, data) in files { try data.write(to: directory.appending(path: path)) }
        var outputs = files.map { Manifest.Output(path: $0.0, bytes: $0.1.count, sha256: sha256($0.1)) }
        if !document.assets.isEmpty {
            guard let scratch = document.assetsDirectory else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "assets"])
            }
            try fileManager.createDirectory(at: directory.appending(path: "assets"), withIntermediateDirectories: true)
            for asset in document.assets {
                try fileManager.copyItem(at: scratch.appending(path: (asset.file as NSString).lastPathComponent),
                                         to: directory.appending(path: asset.file))
                outputs.append(Manifest.Output(path: asset.file, bytes: asset.bytes, sha256: asset.sha256))
            }
        }
        let manifest = Manifest(
            engine: engineName, engineVersion: engineVersion, source: source, options: options,
            ocrPages: document.pageSources.indices.filter { document.pageSources[$0] == .ocr }.map { $0 + 1 },
            warningCount: document.warnings.count,
            outputs: outputs
        )
        try encoder.encode(manifest).write(to: directory.appending(path: "manifest.json"))
    }

    /// Text placed inside an HTML comment can't close it or break the line.
    static func commentSafe(_ text: String) -> String {
        text.replacing("--", with: "—").replacing(/[\r\n]+/, with: " ")
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(file url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 4 << 20), !data.isEmpty { hasher.update(data: data) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
