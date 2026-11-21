import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import NokrenCore

/// Fixtures are generated, not checked in: a 400×200 image, left half opaque red, right half transparent.
struct ImageConverterTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "nokren-img-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func makeImage(width: Int = 400, height: Int = 200) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        return try #require(context.makeImage())
    }

    func write(_ image: CGImage, as type: UTType, name: String, properties: [CFString: Any] = [:]) throws -> URL {
        let url = folder.appending(path: name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    func read(_ url: URL) throws -> (image: CGImage, properties: [CFString: Any]) {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        return (image, properties)
    }

    /// RGBA of one pixel, rendered into sRGB.
    func pixel(_ image: CGImage, x: Int, y: Int) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return data
    }

    func convert(_ source: URL, _ options: ImageConversionOptions) throws -> JobOutcome {
        try ImageConverter.convert(ImageConversionRequest(source: source, destinationDirectory: folder.appending(path: "out"), options: options))
    }

    @Test(arguments: ImageFormat.allCases.filter(\.isAvailable))
    func everyAvailableFormatRoundTrips(_ format: ImageFormat) throws {
        let source = try write(makeImage(), as: .png, name: "rt.png")
        let outcome = try convert(source, ImageConversionOptions(format: format))
        let output = try #require(outcome.outputs.first)
        #expect(output.pathExtension == format.fileExtension)
        #expect(outcome.outputBytes == OutputFile.size(of: output))
        let decoded = try read(output).image
        #expect(decoded.width == 400 && decoded.height == 200)
        #expect(pixel(decoded, x: 50, y: 100)[0] > 200, "red half survives")
        // No temp files left behind.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: output.deletingLastPathComponent().path).filter { $0.hasPrefix(".nokren-") }
        #expect(leftovers.isEmpty)
    }

    @Test func transparencyPreservedOrFlattenedToWhite() throws {
        let source = try write(makeImage(), as: .png, name: "alpha.png")
        let webp = try read(try #require(try convert(source, .init(format: .webp, lossless: true)).outputs.first)).image
        #expect(pixel(webp, x: 350, y: 100)[3] == 0, "WebP keeps transparency")
        let jpeg = try read(try #require(try convert(source, .init(format: .jpeg)).outputs.first)).image
        #expect(pixel(jpeg, x: 350, y: 100).prefix(3).allSatisfy { $0 > 240 }, "JPEG flattens onto white, not black")
    }

    @Test func resizesLongEdgeAndNeverUpscales() throws {
        let source = try write(makeImage(), as: .png, name: "big.png")
        let small = try read(try #require(try convert(source, .init(format: .png, maxPixelSize: 100)).outputs.first)).image
        #expect(small.width == 100 && small.height == 50)
        let same = try read(try #require(try convert(source, .init(format: .png, maxPixelSize: 5000)).outputs.first)).image
        #expect(same.width == 400)
    }

    @Test func stripRemovesGPSAndKeepPreservesIt() throws {
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 55.75, kCGImagePropertyGPSLatitudeRef: "N"]
        let source = try write(makeImage(), as: .jpeg, name: "geo.jpg", properties: [kCGImagePropertyGPSDictionary: gps])
        #expect(try read(source).properties[kCGImagePropertyGPSDictionary] != nil, "fixture has GPS")

        let stripped = try read(try #require(try convert(source, .init(format: .jpeg, metadata: .strip)).outputs.first))
        #expect(stripped.properties[kCGImagePropertyGPSDictionary] == nil)
        let kept = try read(try #require(try convert(source, .init(format: .heic, metadata: .keep)).outputs.first))
        #expect(kept.properties[kCGImagePropertyGPSDictionary] != nil)
    }

    @Test func exifOrientationIsAppliedWhenPixelsAreRewritten() throws {
        // Orientation 6: stored landscape 400×200, displayed portrait 200×400.
        let source = try write(makeImage(), as: .jpeg, name: "rotated.jpg", properties: [kCGImagePropertyOrientation: 6])

        let webp = try read(try #require(try convert(source, .init(format: .webp)).outputs.first))
        #expect(webp.image.width == 200 && webp.image.height == 400, "WebP gets rotated pixels")

        let resized = try read(try #require(try convert(source, .init(format: .jpeg, maxPixelSize: 100)).outputs.first))
        #expect(resized.image.width == 50 && resized.image.height == 100)
        #expect((resized.properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1, "orientation not applied twice")

        let untouched = try read(try #require(try convert(source, .init(format: .heic)).outputs.first))
        #expect(untouched.properties[kCGImagePropertyOrientation] as? Int == 6, "lossless path keeps the tag instead of rotating")
    }

    @Test func neverOverwritesExistingFilesOrTheOriginal() throws {
        let source = try write(makeImage(), as: .jpeg, name: "photo.jpg")
        let original = try Data(contentsOf: source)
        let options = ImageConversionOptions(format: .jpeg, quality: 0.3)
        let first = try ImageConverter.convert(ImageConversionRequest(source: source, destinationDirectory: folder, options: options))
        let second = try ImageConverter.convert(ImageConversionRequest(source: source, destinationDirectory: folder, options: options))
        #expect(first.outputs.first?.lastPathComponent == "photo 2.jpg")
        #expect(second.outputs.first?.lastPathComponent == "photo 3.jpg")
        #expect(try Data(contentsOf: source) == original)
    }

    @Test func cancelledConversionPublishesNothing() throws {
        let source = try write(makeImage(), as: .png, name: "cancel.png")
        let out = folder.appending(path: "cancelled")
        #expect(throws: CancellationError.self) {
            try ImageConverter.convert(ImageConversionRequest(source: source, destinationDirectory: out, options: .init(format: .webp)),
                                       checkCancellation: { throw CancellationError() })
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
    }

    @Test func unreadableInputFailsClearly() throws {
        let bogus = folder.appending(path: "fake.png")
        try Data("not an image".utf8).write(to: bogus)
        #expect(throws: ImageConversionError.self) { try convert(bogus, .init(format: .png)) }
    }
}
