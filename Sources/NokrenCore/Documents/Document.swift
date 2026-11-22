import Foundation

/// One PDF → Markdown job. Codable so history, CLI and the app share it. There is deliberately no
/// password here: specs are persisted in history; the CLI passes a password straight to the extractor.
public struct DocumentConversionRequest: Codable, Sendable, Hashable {
    public var source: URL
    public var destinationDirectory: URL
    public var options: DocumentOptions

    public init(source: URL, destinationDirectory: URL, options: DocumentOptions) {
        self.source = source
        self.destinationDirectory = destinationDirectory
        self.options = options
    }
}

public struct DocumentOptions: Codable, Sendable, Hashable {
    public enum Preset: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
        /// Text layer only; pages without one are reported, not OCR'd (unless `ocr` is set).
        case fast
        /// Text layer plus local OCR for pages without one, and tables detected on the rendered page.
        case balanced
        /// Balanced, written as a package: document.md, index.json, manifest.json and section chunks.
        case agent

        public var id: String { rawValue }
    }

    public var preset: Preset = .balanced
    /// Fast preset only: OCR pages that have no text layer.
    public var ocr = false
    /// Target size of an agent chunk, in estimated tokens. A section larger than this is split at block boundaries.
    public var chunkTokens = 1_500

    public init(preset: Preset = .balanced) {
        self.preset = preset
    }

    /// Agent-Ready is the package preset, and only the package can carry an `assets/` folder that the
    /// Markdown refers to with relative paths; a bare `.md` (Fast, Balanced) would leave them dangling.
    var extractsImages: Bool { preset == .agent }

    /// Field by field with defaults: options saved in settings and history survive new fields.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        preset = try container.decodeIfPresent(Preset.self, forKey: .preset) ?? .balanced
        ocr = try container.decodeIfPresent(Bool.self, forKey: .ocr) ?? false
        chunkTokens = try container.decodeIfPresent(Int.self, forKey: .chunkTokens) ?? 1_500
    }

    var runsOCR: Bool { preset != .fast || ocr }
    var detectsTables: Bool { preset != .fast }
}

/// A piece of the document in reading order, always tied to the page it came from.
public struct DocumentBlock: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case heading, paragraph, listItem, table, image
    }

    public var kind: Kind
    /// Heading level 1...6.
    public var level: Int?
    /// List items: true for "1." style markers.
    public var ordered: Bool?
    /// Inline Markdown (links applied). Tables are complete Markdown tables.
    public var text: String
    /// 1-based page number in the source PDF.
    public var page: Int

    public init(kind: Kind, level: Int? = nil, ordered: Bool? = nil, text: String, page: Int) {
        self.kind = kind
        self.level = level
        self.ordered = ordered
        self.text = text
        self.page = page
    }
}

public struct DocumentWarning: Codable, Sendable, Equatable {
    /// nil when it concerns the whole document.
    public var page: Int?
    public var message: String
}

public struct DocumentOutlineEntry: Codable, Sendable, Equatable {
    public var title: String
    public var level: Int
    public var page: Int?
}

/// One extracted figure, as written into the package. The file is under `assets/`; a consumer that
/// needs to know what the figure shows has to look at it — nothing here describes the content.
public struct DocumentAsset: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// An embedded raster image (photo, screenshot, scanned figure).
        case raster
        /// A vector drawing region of the page, rasterized at a controlled scale.
        case vector
    }

    /// Package-relative path, e.g. "assets/page-012-figure-01.jpg".
    public var file: String
    public var kind: Kind
    /// Page of the asset's first placement; the file is named after it.
    public var page: Int
    /// Every page the asset is placed on, unique and ascending.
    public var pages: [Int]
    public var width: Int
    public var height: Int
    public var bytes: Int
    public var sha256: String
}

/// Everything extracted from one PDF, before rendering.
public struct ExtractedDocument: Sendable {
    public enum PageSource: String, Codable, Sendable {
        /// Text layer.
        case text
        /// Local OCR of the rendered page.
        case ocr
        /// Nothing readable (blank, or no text layer and OCR not run).
        case empty
    }

    public var title: String?
    public var metadata: [String: String]
    public var pageCount: Int
    public var pageSources: [PageSource]
    public var outline: [DocumentOutlineEntry]
    public var blocks: [DocumentBlock]
    /// Link annotations whose anchor text couldn't be placed inline.
    public var links: [DocumentLink]
    public var warnings: [DocumentWarning]
    /// Figures extracted from the document, and the folder their files were written to (nil when
    /// the options didn't ask for images). Filled hashes and byte counts at package build time.
    public var assets: [DocumentAsset]
    public var assetsDirectory: URL?

    init(title: String?, metadata: [String: String], pageCount: Int, pageSources: [PageSource],
         outline: [DocumentOutlineEntry], blocks: [DocumentBlock], links: [DocumentLink],
         warnings: [DocumentWarning], assets: [DocumentAsset] = [], assetsDirectory: URL? = nil) {
        self.title = title
        self.metadata = metadata
        self.pageCount = pageCount
        self.pageSources = pageSources
        self.outline = outline
        self.blocks = blocks
        self.links = links
        self.warnings = warnings
        self.assets = assets
        self.assetsDirectory = assetsDirectory
    }
}

public struct DocumentLink: Codable, Sendable, Equatable {
    public var page: Int
    public var url: String
    public var text: String?
}

public enum DocumentError: Error, LocalizedError, Equatable {
    case unreadable(String)
    case passwordRequired(String)
    case wrongPassword(String)
    case noTextLayer(String)
    case destinationUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let name):
            "“\(name)” isn't a readable PDF. It may be damaged or not a PDF at all."
        case .passwordRequired(let name):
            "“\(name)” is password protected. Open it with the password: nokren doc convert --password … \"\(name)\""
        case .wrongPassword(let name):
            "The password for “\(name)” is wrong."
        case .noTextLayer(let name):
            "“\(name)” has no text layer (it looks scanned). Use the Balanced preset or --ocr to read it with OCR."
        case .destinationUnavailable(let path):
            "Can't write to “\(path)”."
        }
    }
}
