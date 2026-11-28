import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ImageConversionError: Error, LocalizedError {
    case unreadable(String)
    case incomplete(String)
    case noPixelData(String)
    case formatUnavailable(ImageFormat)
    case tooLarge(ImageFormat, Int)
    case encodeFailed(ImageFormat)
    case destinationUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let name): "“\(name)” isn't an image Nokren can read."
        case .incomplete(let name): "“\(name)” is incomplete: the file ends before the image does. It was probably cut off while downloading or copying."
        case .noPixelData(let name):
            "macOS couldn't decode the pixels of “\(name)”. HEIC and AVIF decoding needs IOSurface access, which agent sandboxes "
                + "such as Codex workspace-write block; run the conversion outside the sandbox."
        case .formatUnavailable(let format): "\(format.displayName) encoding isn't available on this Mac."
        case .tooLarge(let format, let limit): "\(format.displayName) supports at most \(limit) px per side. Set a maximum size."
        case .encodeFailed(let format) where format == .heic || format == .avif:
            "Couldn't encode the image as \(format.displayName). Under an agent sandbox that blocks IOSurface (such as Codex workspace-write) "
                + "this encoder can't run; convert outside the sandbox."
        case .encodeFailed(let format): "Couldn't encode the image as \(format.displayName)."
        case .destinationUnavailable(let path): "Can't write to \(path)."
        }
    }
}

public enum ImageConverter {
    /// Synchronous and CPU-bound; the job engine calls it off the main actor.
    /// `checkCancellation` runs right before the result is published, so a cancelled job leaves no file behind.
    public static func convert(_ request: ImageConversionRequest, checkCancellation: () throws -> Void = {}) throws -> JobOutcome {
        let options = request.options
        let format = options.format
        guard format.isAvailable else { throw ImageConversionError.formatUnavailable(format) }

        let name = request.source.lastPathComponent
        guard let source = CGImageSourceCreateWithURL(request.source as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              case let index = CGImageSourceGetPrimaryImageIndex(source),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw ImageConversionError.unreadable(name) }
        if let type = CGImageSourceGetType(source) as String?, endsEarly(request.source, type: type) {
            throw ImageConversionError.incomplete(name)
        }

        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        let longEdge = max(width, height)
        let requestedEdge = options.maxPixelSize.flatMap { $0 > 0 ? $0 : nil } ?? longEdge
        let targetEdge = min(requestedEdge, longEdge)
        let resizing = targetEdge < longEdge
        // WebP viewers ignore orientation metadata, so rotate pixels; resizing goes through the thumbnail path which rotates anyway.
        let bakeOrientation = orientation != 1 && (resizing || format == .webp)

        // Reject before decoding: a huge source would otherwise allocate gigabytes just to fail.
        if format == .webp {
            let scale = Double(targetEdge) / Double(longEdge)
            if Double(max(width, height)) * scale > Double(WebPEncoder.maxDimension) {
                throw ImageConversionError.tooLarge(.webp, WebPEncoder.maxDimension)
            }
        }

        var image: CGImage?
        if resizing || bakeOrientation {
            image = CGImageSourceCreateThumbnailAtIndex(source, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: targetEdge,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
        } else {
            image = CGImageSourceCreateImageAtIndex(source, index, nil)
        }
        guard var image else { throw ImageConversionError.unreadable(name) }
        guard hasPixelData(image) else { throw ImageConversionError.noPixelData(name) }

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
                xmp = xmpPacket(source, index: index, removingOrientation: true)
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

        try checkCancellation()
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

    /// When the HEIF/AVIF decoder can't get an IOSurface (Codex's Seatbelt profile denies `IOSurfaceRootUserClient`), ImageIO
    /// still returns a correctly sized image whose provider has no bytes; drawing it yields a blank, so the job would "succeed".
    /// One row is enough to tell, and stays cheap for tiled HEIC; a real white or transparent image has bytes.
    static func hasPixelData(_ image: CGImage) -> Bool {
        image.cropping(to: CGRect(x: 0, y: image.height / 2, width: image.width, height: 1))?.dataProvider?.data != nil
    }

    /// ImageIO decodes a cut-off JPEG or PNG without an error, filling the missing rows with gray or black, and its status
    /// API reports such files as complete (file-backed and incremental sources alike, macOS 27). So check that the
    /// container reaches its own end before decoding. Other formats already fail to decode when cut.
    static func endsEarly(_ url: URL, type: String) -> Bool {
        guard let uti = UTType(type) else { return false }
        let walk: (UnsafeRawBufferPointer) -> Bool
        if uti.conforms(to: .jpeg) {
            walk = jpegReachesEnd
        } else if uti.conforms(to: .png) {
            walk = pngReachesEnd
        } else if uti.conforms(to: .heif) || uti.conforms(to: .heic) || type == "public.avif" {
            walk = boxesReachEnd
        } else {
            return false
        }
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return false }
        return !data.withUnsafeBytes(walk)
    }

    /// Walks the marker segments; after each SOS skips entropy-coded data (stuffed `FF 00` and restart markers) to the
    /// next marker. Complete once EOI is reached; bytes after it are ignored. An EXIF thumbnail's EOI sits inside APP1,
    /// which is skipped by its length.
    static func jpegReachesEnd(_ bytes: UnsafeRawBufferPointer) -> Bool {
        let count = bytes.count
        guard count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return true }
        var index = 2
        while index < count {
            // libjpeg skips stray bytes before a marker; so do we.
            while index < count, bytes[index] != 0xFF { index += 1 }
            while index < count, bytes[index] == 0xFF { index += 1 }
            guard index < count else { return false }
            let marker = bytes[index]
            index += 1
            switch marker {
            case 0xD9: return true
            case 0x00, 0x01, 0xD0...0xD8: continue
            default:
                guard index + 1 < count else { return false }
                let length = Int(bytes[index]) << 8 | Int(bytes[index + 1])
                guard length >= 2, index + length <= count else { return false }
                index += length
                guard marker == 0xDA else { continue }
                while index + 1 < count {
                    if bytes[index] == 0xFF, bytes[index + 1] != 0, !(0xD0...0xD7).contains(bytes[index + 1]) { break }
                    index += 1
                }
            }
        }
        return false
    }

    /// Complete once the IEND chunk fits in the file.
    static func pngReachesEnd(_ bytes: UnsafeRawBufferPointer) -> Bool {
        let count = bytes.count
        guard count >= 8 else { return true }
        var index = 8
        while index + 8 <= count {
            let length = (0..<4).reduce(0) { $0 << 8 | Int(bytes[index + $1]) }
            let end = index + 12 + length
            guard end <= count else { return false }
            if bytes[index + 4] == 0x49, bytes[index + 5] == 0x45, bytes[index + 6] == 0x4E, bytes[index + 7] == 0x44 { return true }
            index = end
        }
        return false
    }

    /// HEIF and AVIF are ISO BMFF: every top-level box must fit in the file. A truncated file cuts `mdat` short.
    static func boxesReachEnd(_ bytes: UnsafeRawBufferPointer) -> Bool {
        let count = bytes.count
        var index = 0
        while index + 8 <= count {
            // Not a box type (four printable characters): trailing bytes after the last box.
            guard (4..<8).allSatisfy({ (0x20...0x7E).contains(bytes[index + $0]) }) else { return true }
            var size = (0..<4).reduce(0) { $0 << 8 | Int(bytes[index + $1]) }
            if size == 0 { return true } // extends to the end of the file
            if size == 1 {
                guard index + 16 <= count else { return false }
                size = (8..<16).reduce(0) { $0 << 8 | Int(bytes[index + $1]) }
            }
            guard size >= 8, size <= count - index else { return false }
            index += size
        }
        return true
    }

    /// JPEG has no alpha: composite onto white instead of letting transparent pixels turn black.
    static func flattened(_ image: CGImage) throws -> CGImage {
        let space = image.colorSpace.flatMap { $0.model == .rgb && $0.copyICCData() != nil ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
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

    static func xmpPacket(_ source: CGImageSource, index: Int, removingOrientation: Bool) -> Data? {
        guard let metadata = CGImageSourceCopyMetadataAtIndex(source, index, nil),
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
