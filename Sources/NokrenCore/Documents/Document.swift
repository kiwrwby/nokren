import Foundation

/// There is deliberately no password here: specs are persisted in history.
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
        case fast
        case balanced
        case agent

        public var id: String { rawValue }
    }

    public var preset: Preset = .balanced
    public var ocr = false
    public var chunkTokens = 1_500

    public init(preset: Preset = .balanced) {
        self.preset = preset
    }

    /// Only the package can carry an `assets/` folder; a bare `.md` would leave relative image paths dangling.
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

public struct DocumentBlock: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case heading, paragraph, listItem, table, image
    }

    public var kind: Kind
    public var level: Int?
    public var ordered: Bool?
    public var text: String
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
    public var page: Int?
    public var message: String
}

public struct DocumentOutlineEntry: Codable, Sendable, Equatable {
    public var title: String
    public var level: Int
    public var page: Int?
}

/// Nothing here describes what a figure shows; a consumer has to look at the file.
public struct DocumentAsset: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case raster
        case vector
    }

    public var file: String
    public var kind: Kind
    public var page: Int
    public var pages: [Int]
    public var width: Int
    public var height: Int
    public var bytes: Int
    public var sha256: String
}

public struct ExtractedDocument: Sendable {
    public enum PageSource: String, Codable, Sendable {
        case text
        case ocr
        case empty
    }

    public var title: String?
    public var metadata: [String: String]
    public var pageCount: Int
    public var pageSources: [PageSource]
    public var outline: [DocumentOutlineEntry]
    public var blocks: [DocumentBlock]
    public var links: [DocumentLink]
    public var warnings: [DocumentWarning]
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
            String(localized: "“\(name)” isn't a readable PDF. It may be damaged or not a PDF at all.")
        case .passwordRequired(let name):
            String(localized: "“\(name)” is password protected. Open it in Nokren and enter the password, or use: nokren doc convert --password … \"\(name)\"")
        case .wrongPassword(let name):
            String(localized: "The password for “\(name)” is wrong.")
        case .noTextLayer(let name):
            String(localized: "“\(name)” has no text layer (it looks scanned). Use the Balanced preset or --ocr to read it with OCR.")
        case .destinationUnavailable(let path):
            String(localized: "Can't write to “\(path)”.")
        }
    }
}
