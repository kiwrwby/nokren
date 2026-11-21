import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ImageFormat: String, Codable, Sendable, CaseIterable, Identifiable {
    case jpeg, png, webp, avif, heic, tiff, gif

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .jpeg: "JPEG"
        case .png: "PNG"
        case .webp: "WebP"
        case .avif: "AVIF"
        case .heic: "HEIC"
        case .tiff: "TIFF"
        case .gif: "GIF"
        }
    }

    public var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .tiff: "tiff"
        default: rawValue
        }
    }

    var utType: UTType {
        switch self {
        case .jpeg: .jpeg
        case .png: .png
        case .webp: .webP
        case .avif: UTType("public.avif")!
        case .heic: .heic
        case .tiff: .tiff
        case .gif: .gif
        }
    }

    public var supportsAlpha: Bool { self != .jpeg }

    /// Formats whose only mode is lossless; the quality slider doesn't apply.
    public var isAlwaysLossless: Bool { self == .png || self == .tiff || self == .gif }

    /// Formats with a real lossless mode in addition to lossy.
    public var hasLosslessOption: Bool { self == .webp }

    /// WebP goes through libwebp; everything else through ImageIO, whose encoders vary by OS and hardware.
    public var isAvailable: Bool {
        if self == .webp { return true }
        let types = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return types.contains(utType.identifier)
    }
}

public struct ImageConversionOptions: Codable, Sendable, Hashable {
    public enum MetadataPolicy: String, Codable, Sendable, CaseIterable {
        /// Copy EXIF/GPS/IPTC/XMP.
        case keep
        /// Drop camera, location and editing metadata. Color profile and orientation are always kept.
        case strip
    }

    public var format: ImageFormat = .webp
    /// 0…1, used by lossy formats.
    public var quality: Double = 0.82
    public var lossless = false
    /// Longest edge in pixels; nil keeps the original size. Never upscales.
    public var maxPixelSize: Int?
    public var metadata: MetadataPolicy = .strip

    public init(format: ImageFormat = .webp, quality: Double = 0.82, lossless: Bool = false, maxPixelSize: Int? = nil, metadata: MetadataPolicy = .strip) {
        self.format = format
        self.quality = quality
        self.lossless = lossless
        self.maxPixelSize = maxPixelSize
        self.metadata = metadata
    }
}

public struct ImagePreset: Identifiable, Sendable, Hashable {
    public var id: String { name }
    public var name: String
    public var options: ImageConversionOptions

    public static let builtIn: [ImagePreset] = [
        ImagePreset(name: "Web", options: .init(format: .webp, quality: 0.82, maxPixelSize: 2560)),
        ImagePreset(name: "Share", options: .init(format: .jpeg, quality: 0.85, maxPixelSize: 2048)),
        ImagePreset(name: "Compact", options: .init(format: .avif, quality: 0.6)),
        ImagePreset(name: "Lossless", options: .init(format: .png, metadata: .keep)),
    ]
}

public struct ImageConversionRequest: Codable, Sendable, Hashable {
    public var source: URL
    public var destinationDirectory: URL
    public var options: ImageConversionOptions

    public init(source: URL, destinationDirectory: URL, options: ImageConversionOptions) {
        self.source = source
        self.destinationDirectory = destinationDirectory
        self.options = options
    }
}
