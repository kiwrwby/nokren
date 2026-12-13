import Foundation
import NokrenCore
import XCTest

/// Runs against the real ffmpeg/ffprobe discovered on this machine; fixtures are generated in setUp.
/// Skipped when ffmpeg is missing (CI without Homebrew).
final class MediaConverterTests: XCTestCase {
    private var scratch: URL!
    private var toolchain: Toolchain!

    override func setUp() async throws {
        toolchain = Toolchain.discover()
        try XCTSkipUnless(toolchain.ffmpeg != nil, "ffmpeg not found on this machine")
        scratch = FileManager.default.temporaryDirectory.appending(path: "nokren-media-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if scratch != nil { try? FileManager.default.removeItem(at: scratch) }
    }

    // MARK: Fixtures

    /// A 3 s MP4 (H.264 + AAC) straight from ffmpeg's test sources.
    private func makeVideo(name: String, duration: Double = 3) async throws -> URL {
        let url = scratch.appending(path: name)
        let result = try await ProcessRunner.run(toolchain.ffmpeg!, arguments: [
            "-hide_banner", "-y",
            "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30",
            "-f", "lavfi", "-i", "sine=frequency=440",
            "-t", String(format: "%.1f", duration),
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest",
            url.path,
        ])
        XCTAssertEqual(result.exitCode, 0, "fixture generation failed: \(result.stderrTail)")
        return url
    }

    private func probe(_ url: URL) async throws -> MediaConverter.Probe {
        try await MediaConverter.probe(url, ffprobe: toolchain.ffprobe ?? MediaConverter.ffprobeNextTo(toolchain.ffmpeg!))
    }

    // MARK: Audio extraction

    /// The media sheet remembers Convert Video; an audio file then failed with "ffmpeg couldn't convert" and ffmpeg's log.
    func testConvertingAudioAsVideoSaysThereIsNoVideo() async throws {
        let source = scratch.appending(path: "memo.m4a")
        let made = try await ProcessRunner.run(toolchain.ffmpeg!, arguments: [
            "-hide_banner", "-y", "-f", "lavfi", "-i", "sine=frequency=440", "-t", "1", "-c:a", "aac", source.path,
        ])
        XCTAssertEqual(made.exitCode, 0, "fixture generation failed: \(made.stderrTail)")
        var options = MediaConversionOptions()
        options.purpose = .convertVideo
        do {
            _ = try await MediaConverter(toolchain: toolchain).run(MediaConversionRequest(source: source, destinationDirectory: scratch, options: options)) { _ in }
            XCTFail("an audio file converted as video")
        } catch MediaConversionError.noVideoStream(let name) {
            XCTAssertEqual(name, "memo.m4a")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: scratch.path), ["memo.m4a"])
    }

    func testExtractsAudioIntoEveryFormat() async throws {
        let source = try await makeVideo(name: "input.mp4")
        for format in MediaConversionOptions.AudioFormat.allCases {
            var options = MediaConversionOptions()
            options.purpose = .extractAudio
            options.audioFormat = format
            let outcome = try await MediaConverter(toolchain: toolchain).run(
                MediaConversionRequest(source: source, destinationDirectory: scratch, options: options)
            ) { _ in }
            let output = try XCTUnwrap(outcome.outputs.first)
            XCTAssertEqual(output.pathExtension, format.fileExtension)
            XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
            let probed = try await probe(output)
            XCTAssertNotNil(probed.audio, "\(format) output has no audio stream")
        }
    }

    func testStreamCopiesAacIntoM4aAndReencodesWhenAsked() async throws {
        let source = try await makeVideo(name: "copy.mp4")

        var copy = MediaConversionOptions()
        copy.purpose = .extractAudio
        copy.audioFormat = .aac
        let copied = try await MediaConverter(toolchain: toolchain).run(
            MediaConversionRequest(source: source, destinationDirectory: scratch, options: copy)
        ) { _ in }
        XCTAssertEqual(copied.notes.first, "Audio was copied without re-encoding.")
        let copiedProbe = try await probe(try XCTUnwrap(copied.outputs.first))
        XCTAssertEqual(copiedProbe.audio?.codecName, "aac")

        var reencode = copy
        reencode.copyAudioWhenPossible = false
        let encoded = try await MediaConverter(toolchain: toolchain).run(
            MediaConversionRequest(source: source, destinationDirectory: scratch, options: reencode)
        ) { _ in }
        XCTAssertTrue(encoded.notes.isEmpty, "re-encoded job should not claim a copy")
    }

    func testIncompatibleCopyFallsBackToReencode() async throws {
        // AAC source into mp3: copy impossible, so it re-encodes with libmp3lame.
        let source = try await makeVideo(name: "mp3.mp4")
        var options = MediaConversionOptions()
        options.purpose = .extractAudio
        options.audioFormat = .mp3
        let outcome = try await MediaConverter(toolchain: toolchain).run(
            MediaConversionRequest(source: source, destinationDirectory: scratch, options: options)
        ) { _ in }
        let probed = try await probe(try XCTUnwrap(outcome.outputs.first))
        XCTAssertEqual(probed.audio?.codecName, "mp3")
    }

    // MARK: Video conversion

    func testConvertsVideoWithHardwareEncoderAndHeightCap() async throws {
        let source = try await makeVideo(name: "video.mp4")
        var options = MediaConversionOptions()
        options.purpose = .convertVideo
        options.codec = .h264
        options.maxHeight = 240
        let progress = ProgressLog()
        let outcome = try await MediaConverter(toolchain: toolchain).run(
            MediaConversionRequest(source: source, destinationDirectory: scratch, options: options)
        ) { progress.reports.append($0) }
        let output = try XCTUnwrap(outcome.outputs.first)
        XCTAssertEqual(output.pathExtension, "mp4")
        let probed = try await probe(output)
        XCTAssertEqual(probed.video?.codecName, "h264")
        XCTAssertEqual(probed.video?.height, 240)
        XCTAssertEqual(probed.audio?.codecName, "aac")
        XCTAssertFalse(progress.reports.isEmpty, "conversion reported no progress")
    }

    /// A few damaged bytes stop the VideoToolbox decoder for good; the software decoder conceals them.
    func testDamagedVideoStillConverts() async throws {
        let clean = try await makeVideo(name: "clean.mp4")
        let source = scratch.appending(path: "damaged.mp4")
        let remux = try await ProcessRunner.run(toolchain.ffmpeg!, arguments: [
            "-hide_banner", "-y", "-i", clean.path, "-c", "copy", "-movflags", "+faststart", source.path,
        ])
        XCTAssertEqual(remux.exitCode, 0)
        var bytes = try Data(contentsOf: source)
        var seed: UInt64 = 138
        for _ in 0..<40 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let index = 20_000 + Int(seed >> 33) % (bytes.count - 20_000)
            bytes[index] ^= 0xFF
        }
        try bytes.write(to: source)

        var options = MediaConversionOptions()
        options.purpose = .convertVideo
        options.codec = .h264
        let outcome = try await MediaConverter(toolchain: toolchain).run(
            MediaConversionRequest(source: source, destinationDirectory: scratch, options: options)
        ) { _ in }
        let probed = try await probe(try XCTUnwrap(outcome.outputs.first))
        XCTAssertEqual(probed.video?.codecName, "h264")
    }

    func testConvertsToMkvAndWebm() async throws {
        let source = try await makeVideo(name: "containers.mp4")
        for container in [MediaConversionOptions.VideoContainer.mkv, .webm] {
            var options = MediaConversionOptions()
            options.purpose = .convertVideo
            options.container = container
            options.maxHeight = 240
            let outcome = try await MediaConverter(toolchain: toolchain).run(
                MediaConversionRequest(source: source, destinationDirectory: scratch, options: options)
            ) { _ in }
            let output = try XCTUnwrap(outcome.outputs.first)
            XCTAssertEqual(output.pathExtension, container.rawValue)
            let probed = try await probe(output)
            XCTAssertNotNil(probed.video)
            if container == .webm {
                XCTAssertEqual(probed.audio?.codecName ?? "opus", "opus", "webm audio must be opus-compatible")
            }
        }
    }

    // MARK: Safety

    func testCancellationLeavesNoFileAndOriginalUntouched() async throws {
        // VP9 encodes well below realtime, so 30 s of source guarantees the cancel lands mid-encode.
        let source = try await makeVideo(name: "long.mp4", duration: 30)
        var options = MediaConversionOptions()
        options.purpose = .convertVideo
        options.container = .webm
        let converter = MediaConverter(toolchain: toolchain)
        let destination = scratch!
        let request = MediaConversionRequest(source: source, destinationDirectory: destination, options: options)
        let task = Task {
            try await converter.run(request) { _ in }
        }
        try await Task.sleep(for: .milliseconds(700))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "got \(error)")
        }
        // The original survived; no leftovers besides fixtures.
        let files = try FileManager.default.contentsOfDirectory(atPath: scratch.path)
        XCTAssertEqual(files.filter { !$0.hasPrefix(".") }, ["long.mp4"], "stray files: \(files)")
        let hidden = files.filter { $0.hasPrefix(".nokren-") }
        XCTAssertTrue(hidden.isEmpty, "temp file survived cancellation: \(hidden)")
    }

    func testNameCollisionsGetFinderStyleNames() async throws {
        let source = try await makeVideo(name: "collide.mp4")
        var options = MediaConversionOptions()
        options.purpose = .extractAudio
        options.audioFormat = .mp3
        let converter = MediaConverter(toolchain: toolchain)
        let first = try await converter.run(MediaConversionRequest(source: source, destinationDirectory: scratch, options: options)) { _ in }
        let second = try await converter.run(MediaConversionRequest(source: source, destinationDirectory: scratch, options: options)) { _ in }
        XCTAssertEqual(first.outputs.first?.lastPathComponent, "collide.mp3")
        XCTAssertEqual(second.outputs.first?.lastPathComponent, "collide 2.mp3")
    }

    func testUnreadableFileGivesHumanError() async throws {
        let bogus = scratch.appending(path: "bogus.mp4")
        try Data("definitely not a video".utf8).write(to: bogus)
        var options = MediaConversionOptions()
        options.purpose = .extractAudio
        do {
            _ = try await MediaConverter(toolchain: toolchain).run(
                MediaConversionRequest(source: bogus, destinationDirectory: scratch, options: options)
            ) { _ in }
            XCTFail("expected an error")
        } catch let error as MediaConversionError {
            if case .unreadable = error {} else { XCTFail("wrong error: \(error)") }
        }
    }
}

final class ProgressLog: @unchecked Sendable {
    var reports: [JobProgress] = []
}
