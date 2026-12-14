import Foundation
import Synchronization
import Testing
@testable import NokrenCore

/// A Mac without Homebrew has no ffmpeg; audio and movies AVFoundation reads must still reach the engine.
struct TranscriberInputTests {
    private final class Recording: TranscriptionEngine {
        let received = Mutex<[URL]>([])
        func transcribe(audioFile: URL, options: TranscriptionOptions,
                        progress: @escaping @Sendable (JobProgress) -> Void) async throws -> SpeechTranscript {
            received.withLock { $0.append(audioFile) }
            #expect(FileManager.default.fileExists(atPath: audioFile.path))
            return SpeechTranscript(segments: [TranscriptionSegment(start: 0, end: 1, text: "hello")], language: "en")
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

    private func speech(named name: String, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: name)
        let say = try Process.run(URL(filePath: "/usr/bin/say"), arguments: ["-o", file.path, "Hello."])
        say.waitUntilExit()
        return file
    }

    /// Every format of one transcript gets the same number, a taken name of any format moves all of them on, and
    /// nothing already in the folder changes; transcripts exported at the same time never share or skip a format.
    @Test func exportsOfOneTranscriptShareOneSuffix() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "nokren-exports-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let source = try speech(named: "talk.aiff", in: scratch.appending(path: "in"))
        let out = scratch.appending(path: "out", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try Data("unrelated".utf8).write(to: out.appending(path: "talk.srt"))
        try Data("unrelated 2".utf8).write(to: out.appending(path: "talk 3.json"))

        let transcriber = Transcriber(toolchain: Toolchain(ytdlp: nil, ffmpeg: nil, ffprobe: nil, jsRuntime: nil), engine: Recording())
        var options = TranscriptionOptions()
        options.exports = Set(TranscriptionExport.allCases)
        let request = TranscriptionRequest(source: source, destinationDirectory: out, options: options)
        func names(_ outcome: JobOutcome) -> [String] { outcome.outputs.map(\.lastPathComponent).sorted() }

        #expect(names(try await transcriber.run(request) { _ in }) == ["talk 2.json", "talk 2.srt", "talk 2.txt", "talk 2.vtt"])
        #expect(names(try await transcriber.run(request) { _ in }) == ["talk 4.json", "talk 4.srt", "talk 4.txt", "talk 4.vtt"])

        let concurrent = try await withThrowingTaskGroup(of: [String].self) { group in
            for _ in 0..<6 { group.addTask { names(try await transcriber.run(request) { _ in }) } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        for exported in concurrent {
            let stems = Set(exported.map { ($0 as NSString).deletingPathExtension })
            #expect(stems.count == 1 && exported.count == 4, "\(exported)")
        }
        #expect(Set(concurrent.map { ($0[0] as NSString).deletingPathExtension }).count == 6)
        #expect(try String(contentsOf: out.appending(path: "talk.srt"), encoding: .utf8) == "unrelated")
        #expect(try String(contentsOf: out.appending(path: "talk 3.json"), encoding: .utf8) == "unrelated 2")
        let all = try FileManager.default.contentsOfDirectory(atPath: out.path)
        #expect(all.count == 2 + 8 * 4, "no temporary folder or partial group left: \(all.sorted())")
    }

    /// A name the volume refuses midway (too long once " 2" is added) fails the job and leaves no part of the group.
    @Test func aFailedExportLeavesNoFormatBehind() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "nokren-exports-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: scratch) }
        // 249 bytes: "x.json" fits in 255, "x 2.txt" just fits, "x 2.json" doesn't.
        let stem = String(repeating: "x", count: 249)
        let source = try speech(named: stem + ".aiff", in: scratch.appending(path: "in"))
        let out = scratch.appending(path: "out", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: out.appending(path: stem + ".txt"))

        let transcriber = Transcriber(toolchain: Toolchain(ytdlp: nil, ffmpeg: nil, ffprobe: nil, jsRuntime: nil), engine: Recording())
        var options = TranscriptionOptions()
        options.exports = [.txt, .json]
        await #expect(throws: ImageConversionError.self) {
            try await transcriber.run(TranscriptionRequest(source: source, destinationDirectory: out, options: options)) { _ in }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path) == [stem + ".txt"])
        #expect(try String(contentsOf: out.appending(path: stem + ".txt"), encoding: .utf8) == "mine")
    }
}
