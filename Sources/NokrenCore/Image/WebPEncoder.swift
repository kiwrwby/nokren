import Accelerate
import CoreGraphics
import Foundation
import libwebp

/// ImageIO can read WebP but not write it, so encoding goes through libwebp with mux for ICC/XMP chunks.
enum WebPEncoder {
    static let maxDimension = 16383

    static func encode(_ image: CGImage, quality: Double, lossless: Bool, xmp: Data?) throws -> Data {
        let width = image.width
        let height = image.height
        guard width <= maxDimension, height <= maxDimension else {
            throw ImageConversionError.tooLarge(.webp, maxDimension)
        }

        // Keep the source RGB space and tag it; other spaces become sRGB so the file is never untagged non-sRGB.
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let space = image.colorSpace.flatMap { $0.model == .rgb && $0.copyICCData() != nil ? $0 : nil } ?? sRGB
        let icc = space.name == CGColorSpace.sRGB ? nil : space.copyICCData() as Data?

        var writer = WebPMemoryWriter()
        WebPMemoryWriterInit(&writer)
        defer { WebPMemoryWriterClear(&writer) }
        let encoded = try withUnsafeMutablePointer(to: &writer) { writer in
            // The steps of WebPEncodeRGBA, apart because it keeps its caller's pixels alive while it encodes.
            var picture = WebPPicture()
            var config = WebPConfig()
            // 70 is WebPEncodeLosslessRGBA's quality, which means effort there.
            guard WebPConfigPreset(&config, WEBP_PRESET_DEFAULT, lossless ? 70 : Float(min(1, max(0, quality)) * 100)) != 0, WebPPictureInit(&picture) != 0 else { return false }
            config.lossless = lossless ? 1 : 0
            picture.use_argb = lossless ? 1 : 0
            picture.width = Int32(width)
            picture.height = Int32(height)
            picture.writer = WebPMemoryWrite
            picture.custom_ptr = UnsafeMutableRawPointer(writer)
            defer { WebPPictureFree(&picture) }
            try importPixels(of: image, space: space, into: &picture)
            return WebPEncode(&config, &picture) != 0
        }
        guard encoded, let output = writer.mem else { throw ImageConversionError.encodeFailed(.webp) }
        let size = writer.size

        if icc == nil && xmp == nil {
            return Data(bytes: output, count: size)
        }
        return try mux(bitstream: output, size: size, icc: icc, xmp: xmp)
    }

    private static func importPixels(of image: CGImage, space: CGColorSpace, into picture: inout WebPPicture) throws {
        let (width, height, stride) = (image.width, image.height, image.width * 4)
        try autoreleasepool {
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: stride, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let pixels = context.data
            else { throw ImageConversionError.encodeFailed(.webp) }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            // libwebp wants straight alpha; CoreGraphics only renders premultiplied.
            var buffer = vImage_Buffer(data: pixels, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: stride)
            guard vImageUnpremultiplyData_RGBA8888(&buffer, &buffer, vImage_Flags(kvImageNoFlags)) == kvImageNoError,
                  WebPPictureImportRGBA(&picture, pixels.assumingMemoryBound(to: UInt8.self), Int32(stride)) != 0
            else { throw ImageConversionError.encodeFailed(.webp) }
        }
    }

    private static func mux(bitstream: UnsafeMutablePointer<UInt8>, size: Int, icc: Data?, xmp: Data?) throws -> Data {
        guard let mux = WebPMuxNew() else { throw ImageConversionError.encodeFailed(.webp) }
        defer { WebPMuxDelete(mux) }
        var image = WebPData(bytes: bitstream, size: size)
        guard WebPMuxSetImage(mux, &image, 1) == WEBP_MUX_OK else { throw ImageConversionError.encodeFailed(.webp) }

        for (fourcc, payload) in [("ICCP", icc), ("XMP ", xmp)] {
            guard let payload else { continue }
            let status = payload.withUnsafeBytes { raw -> WebPMuxError in
                var chunk = WebPData(bytes: raw.bindMemory(to: UInt8.self).baseAddress, size: raw.count)
                return WebPMuxSetChunk(mux, fourcc, &chunk, 1)
            }
            guard status == WEBP_MUX_OK else { throw ImageConversionError.encodeFailed(.webp) }
        }

        var assembled = WebPData()
        WebPDataInit(&assembled)
        defer { WebPDataClear(&assembled) }
        guard WebPMuxAssemble(mux, &assembled) == WEBP_MUX_OK, let bytes = assembled.bytes else {
            throw ImageConversionError.encodeFailed(.webp)
        }
        return Data(bytes: bytes, count: assembled.size)
    }
}
