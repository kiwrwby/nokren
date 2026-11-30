import Foundation
import Synchronization
import Testing
@testable import NokrenCore

/// A Mac without Homebrew has no ffmpeg; audio and movies AVFoundation reads must still reach the engine.
struct TranscriberInputTests {
    private final class Recording: TranscriptionEngine {
        let received = Mutex<[URL]>([])
        func transcribe(audioFile: URL, options: TranscriptionOptions,
                        progress: @escaping @Sendable (JobProgress) -> Void) async throws -> (segments: [TranscriptionSegment], language: String?) {
            received.withLock { $0.append(audioFile) }
            #expect(FileManager.default.fileExists(atPath: audioFile.path))
            return ([TranscriptionSegment(start: 0, end: 1, text: "hello")], "en")
        }
    }

    @Test func transcribesWithoutFFmpegThroughAVFoundation() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "nokren-no-ffmpeg-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let speech = scratch.appending(path: "speech.aiff")
        let say = try Process.run(URL(filePath: "/usr/bin/say"), arguments: ["-o", speech.path, "Hello from a Mac without Homebrew."])
        say.waitUntilExit()

        let engine = Recording()
        let transcriber = Transcriber(toolchain: Toolchain(ytdlp: nil, ffmpeg: nil, ffprobe: nil, jsRuntime: nil), engine: engine)
        var options = TranscriptionOptions()
        options.exports = [.txt]
        let audio = try await transcriber.run(TranscriptionRequest(source: speech, destinationDirectory: scratch, options: options)) { _ in }
        #expect(engine.received.withLock { $0 } == [speech])
        #expect(audio.outputs.map(\.lastPathComponent) == ["speech.txt"])

        // A movie's audio track is read in place.
        guard let ffmpeg = Toolchain.discover().ffmpeg else { return }
        let movie = scratch.appending(path: "talk.mov")
        let fixture = try await ProcessRunner.run(ffmpeg, arguments: ["-hide_banner", "-y", "-f", "lavfi", "-i", "testsrc2=size=160x90:rate=10",
                                                                      "-i", speech.path, "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac",
                                                                      "-shortest", movie.path])
        #expect(fixture.exitCode == 0)
        let video = try await transcriber.run(TranscriptionRequest(source: movie, destinationDirectory: scratch, options: options)) { _ in }
        #expect(engine.received.withLock { $0.last } == movie)
        #expect(video.outputs.map(\.lastPathComponent) == ["talk.txt"])

        // What AVFoundation can't read still asks for ffmpeg.
        let webm = scratch.appending(path: "clip.webm")
        try Data("not a movie".utf8).write(to: webm)
        await #expect(throws: MediaConversionError.self) {
            try await transcriber.run(TranscriptionRequest(source: webm, destinationDirectory: scratch, options: options)) { _ in }
        }
    }
}
