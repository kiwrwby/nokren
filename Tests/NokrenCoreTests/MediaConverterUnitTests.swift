import Foundation
import Testing
@testable import NokrenCore

/// The blocks are ffmpeg 9's `-progress pipe:1` output: `total_size` comes before `out_time_us`.
@Suite struct MediaProgressTrackerTests {
    private func block(size: String, microseconds: String, end: Bool = false) -> [String] {
        ["frame=90", "fps=30.00", "bitrate=N/A", "total_size=\(size)", "out_time_us=\(microseconds)",
         "out_time_ms=\(microseconds)", "speed=1.5x", "progress=\(end ? "end" : "continue")"]
    }

    private func feed(_ tracker: MediaProgressTracker, _ lines: [String], at now: Date) -> [JobProgress] {
        lines.compactMap { tracker.ingest($0, now: now) }
    }

    @Test func oneUpdatePerBlockCarriesFractionAndSpeed() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let tracker = MediaProgressTracker(duration: 10, now: start)
        let first = feed(tracker, block(size: "1000000", microseconds: "2000000"), at: start + 1)
        let second = feed(tracker, block(size: "2000000", microseconds: "4000000"), at: start + 1.3)

        #expect(first.count == 1 && second.count == 1)
        #expect(first[0].fraction == 0.2)
        #expect(first[0].bytesPerSecond == 1_000_000)
        // Less than 0.5 s later the speed is kept, not dropped, and the fraction still advances.
        #expect(second[0].fraction == 0.4)
        #expect(second[0].bytesDone == 2_000_000)
        #expect(second[0].bytesPerSecond == 1_000_000)
    }

    /// The muxer writes in bursts; a stretch without growth showed "0 bytes/s" while the conversion ran.
    @Test func anIntervalWithoutOutputHasNoSpeed() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let tracker = MediaProgressTracker(duration: 10, now: start)
        let held = feed(tracker, block(size: "0", microseconds: "1000000"), at: start + 1)
        _ = feed(tracker, block(size: "1000000", microseconds: "2000000"), at: start + 2)
        let stalled = feed(tracker, block(size: "1000000", microseconds: "3000000"), at: start + 3)
        #expect(held[0].bytesPerSecond == nil)
        #expect(stalled[0].bytesPerSecond == nil)
        #expect(stalled[0].fraction == 0.3)
    }

    @Test func notAvailableValuesKeepTheLastKnownProgress() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let tracker = MediaProgressTracker(duration: 10, now: start)
        _ = feed(tracker, block(size: "500", microseconds: "5000000"), at: start + 1)
        let update = feed(tracker, block(size: "N/A", microseconds: "N/A", end: true), at: start + 2)
        #expect(update.count == 1)
        #expect(update[0].fraction == 0.5)
        #expect(update[0].bytesDone == 500)
    }
}

@Suite struct MediaArgumentsTests {
    private let probe = MediaConverter.Probe(
        duration: 10,
        video: .init(codecType: "video", codecName: "h264", width: 1920, height: 1080),
        audio: .init(codecType: "audio", codecName: "aac"),
        frameRate: 30
    )

    private func arguments(_ configure: (inout MediaConversionOptions) -> Void) -> [String] {
        var options = MediaConversionOptions()
        options.purpose = .convertVideo
        configure(&options)
        let request = MediaConversionRequest(source: URL(filePath: "/tmp/in.mov"), destinationDirectory: URL(filePath: "/tmp"), options: options)
        return MediaConverter.arguments(request: request, probe: probe)
    }

    @Test func hardwareEncodesDecodeInHardwareBeforeTheInput() {
        for codec in [MediaConversionOptions.VideoCodec.h264, .hevc] {
            let args = arguments { $0.codec = codec; $0.maxHeight = 720 }
            #expect(Array(args.prefix(3)) == ["-hwaccel", "videotoolbox", "-i"])
            #expect(args.contains("scale=-2:720"))
        }
    }

    @Test func copyVP9AndAudioExtractionKeepTheSoftwareDecoder() {
        #expect(!arguments { $0.copyVideoWhenPossible = true }.contains("-hwaccel"))
        #expect(!arguments { $0.container = .webm; $0.codec = .vp9 }.contains("-hwaccel"))
        #expect(!arguments { $0.purpose = .extractAudio }.contains("-hwaccel"))
    }
}
