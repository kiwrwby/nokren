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

        // Keep the source RGB space (Display P3 stays P3) and tag it. Other models, and RGB spaces without an ICC
        // representation (extended/linear), are converted to sRGB so the file is never untagged non-sRGB.
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let space = image.colorSpace.flatMap { $0.model == .rgb && $0.copyICCData() != nil ? $0 : nil } ?? sRGB
        let icc = space.name == CGColorSpace.sRGB ? nil : space.copyICCData() as Data?

        let stride = width * 4
        var pixels = [UInt8](repeating: 0, count: stride * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: stride, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            // libwebp wants straight alpha; CoreGraphics only renders premultiplied.
            var vbuffer = vImage_Buffer(data: buffer.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: stride)
            return vImageUnpremultiplyData_RGBA8888(&vbuffer, &vbuffer, vImage_Flags(kvImageNoFlags)) == kvImageNoError
        }
        guard drawn else { throw ImageConversionError.encodeFailed(.webp) }

        var output: UnsafeMutablePointer<UInt8>?
        let size = pixels.withUnsafeBufferPointer { buffer in
            lossless
                ? WebPEncodeLosslessRGBA(buffer.baseAddress, Int32(width), Int32(height), Int32(stride), &output)
                : WebPEncodeRGBA(buffer.baseAddress, Int32(width), Int32(height), Int32(stride), Float(min(1, max(0, quality)) * 100), &output)
        }
        guard size > 0, let output else { throw ImageConversionError.encodeFailed(.webp) }
        defer { WebPFree(output) }

        if icc == nil && xmp == nil {
            return Data(bytes: output, count: size)
        }
        return try mux(bitstream: output, size: size, icc: icc, xmp: xmp)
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
