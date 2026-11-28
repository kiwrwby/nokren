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

    // MARK: Truncated files (NK-003, 2026-11-26)

    /// Noise compresses badly, so the scan data is most of the file and a cut lands inside it.
    func noise(width: Int = 900, height: Int = 600) throws -> CGImage {
        var generator = SystemRandomNumberGenerator()
        var bytes = (0..<(width * height * 4)).map { _ in UInt8.random(in: 0...255, using: &generator) }
        for index in stride(from: 3, to: bytes.count, by: 4) { bytes[index] = 255 }
        let context = try #require(CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return try #require(context.makeImage())
    }

    func truncated(_ url: URL, keeping fraction: Double? = nil, droppingLast count: Int = 0, name: String) throws -> URL {
        let data = try Data(contentsOf: url)
        let kept = fraction.map { Int(Double(data.count) * $0) } ?? data.count - count
        let target = folder.appending(path: name)
        try data.prefix(kept).write(to: target)
        return target
    }

    func expectIncomplete(_ source: URL, _ comment: Comment) {
        let error = #expect(throws: ImageConversionError.self, comment) { try convert(source, .init(format: .png)) }
        guard case .incomplete = error else {
            Issue.record("\(comment): expected .incomplete, got \(String(describing: error))")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "out/\(source.deletingPathExtension().lastPathComponent).png").path))
    }

    @Test func truncatedJPEGFailsInsteadOfPaddingWithGray() throws {
        let image = try noise()
        let baseline = try write(image, as: .jpeg, name: "baseline.jpg")
        // The EXIF thumbnail is a whole JPEG inside APP1, with its own end marker before the cut.
        let thumbnailed = try write(image, as: .jpeg, name: "thumbnailed.jpg",
                                    properties: [kCGImageDestinationEmbedThumbnail: true])
        let progressive = try write(image, as: .jpeg, name: "progressive.jpg",
                                    properties: [kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: true]])
        expectIncomplete(try truncated(baseline, keeping: 0.5, name: "baseline-half.jpg"), "baseline cut in the scan")
        expectIncomplete(try truncated(baseline, keeping: 0.02, name: "baseline-head.jpg"), "only the first rows")
        expectIncomplete(try truncated(baseline, droppingLast: 2, name: "baseline-no-eoi.jpg"), "end marker missing")
        expectIncomplete(try truncated(thumbnailed, keeping: 0.6, name: "thumbnailed-cut.jpg"), "thumbnail's end marker doesn't count")
        expectIncomplete(try truncated(progressive, keeping: 0.5, name: "progressive-half.jpg"), "progressive cut between scans")
    }

    @Test func truncatedPNGAndHEICSayTheFileIsIncomplete() throws {
        let image = try noise()
        expectIncomplete(try truncated(try write(image, as: .png, name: "full.png"), keeping: 0.5, name: "half.png"), "PNG without IEND")
        expectIncomplete(try truncated(try write(image, as: .heic, name: "full.heic"), keeping: 0.5, name: "half.heic"), "HEIC box past the end")
    }

    @Test func completeGrayAndPaddedImagesStillConvert() throws {
        // A legitimately mid-gray picture is what a gray-fill heuristic would wrongly reject.
        let gray = try write(try solid(gray: 0.5, alpha: 1, width: 900, height: 600), as: .jpeg, name: "gray.jpg")
        let decoded = try read(try #require(try convert(gray, .init(format: .png)).outputs.first)).image
        #expect(decoded.width == 900 && pixel(decoded, x: 450, y: 590).prefix(3).allSatisfy { (120...136).contains($0) })

        // Trailing bytes after the end marker (padding, appended data, MPF) don't make a file incomplete.
        for (type, ext) in [(UTType.jpeg, "jpg"), (.png, "png"), (.heic, "heic")] {
            let full = try write(try noise(width: 300, height: 200), as: type, name: "padded.\(ext)")
            let handle = try FileHandle(forWritingTo: full)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(repeating: 0, count: 64))
            try handle.close()
            let outcome = try ImageConverter.convert(ImageConversionRequest(source: full, destinationDirectory: folder.appending(path: "padded-\(ext)"),
                                                                              options: .init(format: .png)))
            #expect(outcome.outputs.count == 1, "\(ext) with trailing bytes")
        }
    }

    // MARK: Decoder returning no pixels (Codex workspace-write sandbox, 2026-11-23)

    func solid(gray: CGFloat, alpha: CGFloat, width: Int = 64, height: Int = 48) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: gray, alpha: alpha)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    @Test func imageWithoutPixelDataIsDetected() throws {
        // What ImageIO hands back when the HEIF decoder can't get an IOSurface: right size, no bytes behind it.
        var callbacks = CGDataProviderSequentialCallbacks(version: 0, getBytes: { _, _, _ in 0 }, skipForward: { _, _ in 0 },
                                                          rewind: { _ in }, releaseInfo: nil)
        let provider = try #require(CGDataProvider(sequentialInfo: nil, callbacks: &callbacks))
        let empty = try #require(CGImage(width: 511, height: 510, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 511 * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        #expect(!ImageConverter.hasPixelData(empty))
        #expect(ImageConverter.hasPixelData(try solid(gray: 1, alpha: 1)), "white has bytes")
        #expect(ImageConverter.hasPixelData(try solid(gray: 0, alpha: 0)), "fully transparent has bytes")
        #expect(ImageConverter.hasPixelData(try makeImage(width: 1, height: 1)))
    }

    @Test(arguments: [(1.0, 1.0), (0.0, 1.0), (0.0, 0.0)])
    func whiteBlackAndTransparentHEICStillConvert(gray: Double, alpha: Double) throws {
        let source = try write(try solid(gray: gray, alpha: alpha, width: 600, height: 400), as: .heic, name: "solid-\(gray)-\(alpha).heic")
        let outcome = try convert(source, .init(format: .webp, lossless: true, maxPixelSize: 300))
        let decoded = try read(try #require(outcome.outputs.first)).image
        #expect(decoded.width == 300 && decoded.height == 200)
        let value = pixel(decoded, x: 150, y: 100)
        if alpha == 0 {
            #expect(value[3] < 8)
        } else {
            #expect(value[3] == 255 && value.prefix(3).allSatisfy { gray == 1 ? $0 > 247 : $0 < 8 })
        }
    }

    /// The real failure, end to end: the CLI under a Seatbelt profile that denies only IOSurface, as Codex's does.
    @Test(.enabled(if: BrowserDownloadSandbox.isAvailable))
    func heicUnderASandboxWithoutIOSurfaceFailsInsteadOfWritingABlank() async throws {
        // swiftpm-testing-helper loads the test bundle by path; the nokren product sits next to it.
        let bundlePath = try #require(ProcessInfo.processInfo.arguments.first { $0.contains(".xctest/") })
        let bundleEnd = try #require(bundlePath.range(of: ".xctest/")).lowerBound
        let products = URL(filePath: String(bundlePath[..<bundleEnd])).deletingLastPathComponent()
        let nokren = products.appending(path: "nokren")
        try #require(FileManager.default.isExecutableFile(atPath: nokren.path), "build the nokren product first (swift build)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let source = try write(makeImage(width: 1200, height: 800), as: .heic, name: "sandboxed.heic")
        let profile = #"(version 1)(allow default)(deny iokit-open (iokit-user-client-class "IOSurfaceRootUserClient"))"#
        func run(_ output: URL, sandboxed: Bool) async throws -> ProcessResult {
            let arguments = ["convert", "--format", "webp", "--max-size", "512", "--to", output.path, source.path]
            // The CLI counts successful jobs for the app's support note: keep that out of the user's file.
            let environment = ProcessInfo.processInfo.environment.merging(["NOKREN_SUPPORT_FILE": folder.appending(path: "support.json").path]) { $1 }
            return try await ProcessRunner.run(sandboxed ? BrowserDownloadSandbox.executable : nokren,
                                               arguments: sandboxed ? ["-p", profile, nokren.path] + arguments : arguments,
                                               environment: environment, workingDirectory: folder)
        }

        let control = folder.appending(path: "control")
        #expect(try await run(control, sandboxed: false).exitCode == 0)
        let good = try read(try #require(try FileManager.default.contentsOfDirectory(at: control, includingPropertiesForKeys: nil).first)).image
        #expect(good.width == 512 && pixel(good, x: 100, y: 170)[0] > 200, "unsandboxed control converts correctly")

        let confined = folder.appending(path: "confined")
        let result = try await run(confined, sandboxed: true)
        #expect(result.exitCode != 0)
        #expect(result.stderrTail.joined().contains("IOSurface"), "the error says why: \(result.stderrTail)")
        #expect((try? FileManager.default.contentsOfDirectory(atPath: confined.path))?.isEmpty ?? true, "no blank file published")
    }
}
