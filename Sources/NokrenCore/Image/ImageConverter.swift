import CoreGraphics
import Foundation
import ImageIO

public enum ImageConversionError: Error, LocalizedError {
    case unreadable(String)
    case formatUnavailable(ImageFormat)
    case tooLarge(ImageFormat, Int)
    case encodeFailed(ImageFormat)
    case destinationUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let name): "“\(name)” isn't an image Nokren can read."
        case .formatUnavailable(let format): "\(format.displayName) encoding isn't available on this Mac."
        case .tooLarge(let format, let limit): "\(format.displayName) supports at most \(limit) px per side. Set a maximum size."
        case .encodeFailed(let format): "Couldn't encode the image as \(format.displayName)."
        case .destinationUnavailable(let path): "Can't write to \(path)."
        }
    }
}

public enum ImageConverter {
    /// Synchronous and CPU-bound; the job engine calls it off the main actor.
    public static func convert(_ request: ImageConversionRequest) throws -> JobOutcome {
        let options = request.options
        let format = options.format
        guard format.isAvailable else { throw ImageConversionError.formatUnavailable(format) }

        let name = request.source.lastPathComponent
        guard let source = CGImageSourceCreateWithURL(request.source as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw ImageConversionError.unreadable(name) }

        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        let longEdge = max(width, height)
        let targetEdge = min(options.maxPixelSize ?? longEdge, longEdge)
        let resizing = targetEdge < longEdge
        // WebP viewers ignore orientation metadata, so rotate pixels; resizing goes through the thumbnail path which rotates anyway.
        let bakeOrientation = orientation != 1 && (resizing || format == .webp)

        var image: CGImage?
        if resizing || bakeOrientation {
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: targetEdge,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
        } else {
            image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard var image else { throw ImageConversionError.unreadable(name) }

        var notes: [String] = []
        if CGImageSourceGetCount(source) > 1 {
            notes.append("Only the first frame was converted.")
        }
        if !format.supportsAlpha, image.hasAlpha {
            image = try flattened(image)
        }
        let outputOrientation = bakeOrientation ? 1 : orientation

        let directory = request.destinationDirectory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw ImageConversionError.destinationUnavailable(directory.path)
        }
        let temporary = OutputFile.temporaryURL(in: directory, fileExtension: format.fileExtension)
        defer { try? FileManager.default.removeItem(at: temporary) }

        if format == .webp {
            var xmp: Data?
            if options.metadata == .keep {
                xmp = xmpPacket(source, removingOrientation: true)
                if xmp == nil, properties[kCGImagePropertyExifDictionary] != nil {
                    notes.append("Some metadata couldn't be carried over to WebP.")
                }
            }
            let data = try WebPEncoder.encode(image, quality: options.quality, lossless: options.lossless, xmp: xmp)
            do {
                try data.write(to: temporary)
            } catch {
                throw ImageConversionError.destinationUnavailable(directory.path)
            }
        } else {
            guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, format.utType.identifier as CFString, 1, nil) else {
                throw ImageConversionError.destinationUnavailable(directory.path)
            }
            let imageProperties = destinationProperties(
                source: properties, options: options, orientation: outputOrientation,
                width: image.width, height: image.height
            )
            CGImageDestinationAddImage(destination, image, imageProperties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw ImageConversionError.encodeFailed(format) }
        }

        let baseName = request.source.deletingPathExtension().lastPathComponent
        let output: URL
        do {
            output = try OutputFile.commit(temporary, directory: directory, baseName: baseName, fileExtension: format.fileExtension)
        } catch {
            throw ImageConversionError.destinationUnavailable(directory.path)
        }
        return JobOutcome(
            outputs: [output],
            inputBytes: OutputFile.size(of: request.source),
            outputBytes: OutputFile.size(of: output),
            notes: notes
        )
    }

    static func destinationProperties(source: [CFString: Any], options: ImageConversionOptions, orientation: UInt32, width: Int, height: Int) -> [CFString: Any] {
        var result: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
        if !options.format.isAlwaysLossless {
            result[kCGImageDestinationLossyCompressionQuality] = options.quality
        }
        if options.metadata == .keep {
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary,
                        kCGImagePropertyExifAuxDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyMakerAppleDictionary] {
                if let value = source[key] { result[key] = value }
            }
            for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] {
                if let value = source[key] { result[key] = value }
            }
            if var exif = result[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                exif[kCGImagePropertyExifPixelXDimension] = width
                exif[kCGImagePropertyExifPixelYDimension] = height
                result[kCGImagePropertyExifDictionary] = exif
            }
        }
        var tiff = result[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        if options.metadata == .keep || options.format == .tiff {
            tiff[kCGImagePropertyTIFFOrientation] = orientation
            if options.format == .tiff { tiff[kCGImagePropertyTIFFCompression] = 5 } // LZW
            result[kCGImagePropertyTIFFDictionary] = tiff
        }
        return result
    }

    /// JPEG has no alpha: composite onto white instead of letting transparent pixels turn black.
    static func flattened(_ image: CGImage) throws -> CGImage {
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ImageConversionError.encodeFailed(.jpeg) }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        guard let result = context.makeImage() else { throw ImageConversionError.encodeFailed(.jpeg) }
        return result
    }

    static func xmpPacket(_ source: CGImageSource, removingOrientation: Bool) -> Data? {
        guard let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
              let mutable = CGImageMetadataCreateMutableCopy(metadata) else { return nil }
        if removingOrientation {
            CGImageMetadataRemoveTagWithPath(mutable, nil, "tiff:Orientation" as CFString)
        }
        return CGImageMetadataCreateXMPData(mutable, nil) as Data?
    }
}

extension CGImage {
    var hasAlpha: Bool {
        switch alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }
}
