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
