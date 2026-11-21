import CoreGraphics
import ImageIO
import NokrenCore
import UniformTypeIdentifiers
import XCTest

/// Not a CI test: run with `NOKREN_PROFILE=1 swift test --filter WebPProfileTests`.
/// Measures the HEIC → WebP pipeline on real photos: decode-only, RGBA preparation (CGContext draw +
/// vImage unpremultiply, the same calls WebPEncoder makes), and full conversion, so the encode phase
/// is total − decode − prep. Peak footprint is sampled after each phase.
final class WebPProfileTests: XCTestCase {
    private struct Sample {
        let url: URL
        let megapixels: Double
    }

    func testProfileRealPhotos() throws {
        guard ProcessInfo.processInfo.environment["NOKREN_PROFILE"] == "1" else {
            throw XCTSkip("Set NOKREN_PROFILE=1 to run the profiling pass")
        }
        let scratch = FileManager.default.temporaryDirectory.appending(path: "nokren-profile-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let samples = try makeSamples(in: scratch)
        let qualities: [Double] = [0.6, 0.82, 0.9]

        print("file, MP, q, decode, prep, total, encode≈, footprintΔMB, outputMB")
        for sample in samples {
            let decoded = try decodePhase(sample.url)
            for quality in qualities {
                try profile(sample: sample, decoded: decoded, quality: quality, directory: scratch)
            }
        }
    }

    // MARK: Phases

    private func decodePhase(_ url: URL) throws -> (image: CGImage, seconds: Double) {
        let clock = ContinuousClock()
        let start = clock.now
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary))
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let image = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide(url),
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary))
        return (image, (clock.now - start).seconds)
    }

    private func prepPhase(_ image: CGImage) -> (pixels: [UInt8], seconds: Double) {
        let clock = ContinuousClock()
        let start = clock.now
        let width = image.width, height = image.height
        let stride = width * 4
        var pixels = [UInt8](repeating: 0, count: stride * height)
        let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        _ = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: stride, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return (pixels, (clock.now - start).seconds)
    }

    private func profile(sample: Sample, decoded: (image: CGImage, seconds: Double), quality: Double, directory: URL) throws {
        let clock = ContinuousClock()
        let prep = prepPhase(decoded.image)
        _ = prep.pixels

        let footprintBefore = Self.footprint
        let start = clock.now
        let output = try ImageConverter.convert(ImageConversionRequest(
            source: sample.url,
            destinationDirectory: directory,
            options: ImageConversionOptions(format: .webp, quality: quality)
        ))
        let total = (clock.now - start).seconds
        let encode = total - decoded.seconds - prep.seconds

        let size = (try? FileManager.default.attributesOfItem(atPath: output.outputs[0].path)[.size] as? Int64) ?? 0
        let fields = [sample.url.lastPathComponent,
                      String(format: "%.1f", sample.megapixels),
                      String(format: "%.2f", quality),
                      String(format: "%.2fs", decoded.seconds),
                      String(format: "%.2fs", prep.seconds),
                      String(format: "%.2fs", total),
                      String(format: "%.2fs", encode),
                      String(format: "%.0fMB", (Self.footprint - footprintBefore) / 1_048_576),
                      String(format: "%.1fMB", Double(size) / 1_048_576)]
        print(fields.joined(separator: ", "))
    }

    // MARK: Samples

    /// Real photos (natural noise stresses WebP analysis far more than gradients): the stock 14.7 MP
    /// desktop picture, a ~24 MP upscale, and a 1.4 MP reduction, all written as HEIC.
    private func makeSamples(in scratch: URL) throws -> [Sample] {
        let original = URL(fileURLWithPath: "/System/Library/Desktop Pictures/iMac Blue.heic")
        guard FileManager.default.fileExists(atPath: original.path) else {
            throw XCTSkip("Stock photo \(original.path) not present on this Mac")
        }
        var samples: [Sample] = []
        for (edge, label) in [(6000.0, "24mp"), (nil as Double?, "stock"), (1200.0, "1.4mp")] {
            let target = scratch.appending(path: "\(label).heic")
            if let edge {
                try Self.resample(original, maxEdge: Int(edge), to: target)
            } else {
                try FileManager.default.copyItem(at: original, to: target)
            }
            let mp = try Self.megapixels(of: target)
            samples.append(Sample(url: target, megapixels: mp))
        }
        return samples
    }

    private func maxSide(_ url: URL) -> Int {
        let props = try? CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil) as? [CFString: Any]
        let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        return max(w, h)
    }

    private static func megapixels(of url: URL) throws -> Double {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let w = try XCTUnwrap(props[kCGImagePropertyPixelWidth] as? Int)
        let h = try XCTUnwrap(props[kCGImagePropertyPixelHeight] as? Int)
        return Double(w * h) / 1_000_000
    }

    private static func resample(_ source: URL, maxEdge: Int, to target: URL) throws {
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(source as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge,
        ] as CFDictionary))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(target as CFURL, UTType.heic.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        try XCTUnwrap(CGImageDestinationFinalize(destination))
    }

    // MARK: Utilities

    private static var footprint: Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint)
    }
}

private extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
