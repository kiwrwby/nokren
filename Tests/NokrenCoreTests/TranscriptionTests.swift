import Foundation
@testable import NokrenCore
import XCTest

/// End-to-end transcription against the real WhisperKit backend and real speech synthesized with `say`.
/// Opt-in, because they need the network once and several seconds of Neural Engine time. The model is downloaded
/// into the home folder, so the run must have its own:
/// `CFFIXED_USER_HOME=$(mktemp -d) NOKREN_TRANSCRIBE=1 swift test --filter TranscriptionTests`
final class TranscriptionTests: XCTestCase {
    private var scratch: URL!
    private var transcriber: Transcriber!

    override func setUp() async throws {
        guard ProcessInfo.processInfo.environment["NOKREN_TRANSCRIBE"] == "1" else {
            throw XCTSkip("Set NOKREN_TRANSCRIBE=1 to run transcription tests (downloads a model on first use)")
        }
        let realHome = String(cString: getpwuid(getuid()).pointee.pw_dir)
        guard !TranscriptionModel.modelsDirectory.path.hasPrefix(realHome + "/") else {
            XCTFail("Set CFFIXED_USER_HOME to a scratch folder: the model and Core ML caches go there")
            throw XCTSkip("not isolated")
        }
        scratch = FileManager.default.temporaryDirectory.appending(path: "nokren-transcribe-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        transcriber = Transcriber(toolchain: Toolchain.discover())
        if !TranscriptionModel.isDownloaded("openai_whisper-base") {
            _ = try await TranscriptionModel.download("openai_whisper-base")
        }
    }

    override func tearDown() async throws {
        if scratch != nil { try? FileManager.default.removeItem(at: scratch) }
    }

    // MARK: Fixtures

    private func say(_ text: String, voice: String, rate: Int? = nil, name: String) throws -> URL {
        let url = scratch.appending(path: name)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", voice] + (rate.map { ["-r", String($0)] } ?? []) + ["-o", url.path, text]
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "say failed for \(voice)")
        return url
    }

    private var options: TranscriptionOptions {
        var options = TranscriptionOptions()
        options.model = "openai_whisper-base"
        options.exports = [.txt, .srt, .json]
        return options
    }

    // MARK: Tests

    func testTranscribesEnglishSpeechWithSaneTimestamps() async throws {
        let speech = try say("The quick brown fox jumps over the lazy dog. Nokren converts media files on the Mac.",
                             voice: "Daniel", name: "english.aiff")
        let outcome = try await transcriber.run(TranscriptionRequest(source: speech, destinationDirectory: scratch, options: options)) { _ in }
        let text = try XCTUnwrap(String(contentsOf: outcome.outputs.first { $0.pathExtension == "txt" } ?? outcome.outputs[0], encoding: .utf8))
        let lower = text.lowercased()
        XCTAssertTrue(lower.contains("fox") || lower.contains("dog"), "unexpected transcription: \(text)")
        let jsonURL = try XCTUnwrap(outcome.outputs.first { $0.pathExtension == "json" })
        let json = try String(contentsOf: jsonURL, encoding: .utf8)
        XCTAssertTrue(json.contains("segments"), "json export missing segments")
        let written = outcome.outputs.compactMap(OutputFile.size(of:)).reduce(0, +)
        XCTAssertEqual(outcome.outputBytes, written, "the table's Size column shows outputBytes")
    }

    func testTranscribesRussianSpeech() async throws {
        let speech = try say("Меня зовут Милена. Я живу в Москве и очень люблю яблоки.", voice: "Milena", name: "russian.aiff")
        var russian = options
        russian.language = "ru"
        russian.exports = [.txt]
        let outcome = try await transcriber.run(TranscriptionRequest(source: speech, destinationDirectory: scratch, options: russian)) { _ in }
        let text = try String(contentsOf: XCTUnwrap(outcome.outputs.first), encoding: .utf8).lowercased()
        let hits = ["милена", "яблоки", "москве", "зовут"].filter { text.contains($0) }
        XCTAssertGreaterThanOrEqual(hits.count, 2, "unexpected transcription: \(text)")
    }

    func testExtractsAudioFromVideoBeforeTranscribing() async throws {
        let speech = try say("Sunrise over the mountains, and the city slowly wakes up.", voice: "Daniel", name: "video-src.aiff")
        let video = scratch.appending(path: "talk.mp4")
        let ffmpeg = try XCTUnwrap(Toolchain.discover().ffmpeg)
        let result = try await ProcessRunner.run(ffmpeg, arguments: [
            "-hide_banner", "-y", "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=15",
            "-i", speech.path, "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", video.path,
        ])
        XCTAssertEqual(result.exitCode, 0, "fixture failed: \(result.stderrTail)")
        let outcome = try await transcriber.run(TranscriptionRequest(source: video, destinationDirectory: scratch, options: options)) { _ in }
        XCTAssertTrue(outcome.notes.contains { $0.contains("extracted") }, "video path should note audio extraction: \(outcome.notes)")
        let text = try String(contentsOf: XCTUnwrap(outcome.outputs.first { $0.pathExtension == "txt" }), encoding: .utf8).lowercased()
        XCTAssertTrue(text.contains("mountains") || text.contains("city"), "unexpected transcription: \(text)")
    }

    func testTimestampsAdvanceAndStayWithinDuration() async throws {
        let speech = try say("One two three four five six seven eight nine ten. Eleven twelve thirteen fourteen fifteen.", voice: "Daniel", name: "timestamps.aiff")
        let outcome = try await transcriber.run(TranscriptionRequest(source: speech, destinationDirectory: scratch, options: options)) { _ in }
        let jsonURL = try XCTUnwrap(outcome.outputs.first { $0.pathExtension == "json" })
        struct Export: Codable { struct Segment: Codable { let start: Double; let end: Double; let text: String }; let segments: [Segment] }
        let export = try JSONDecoder().decode(Export.self, from: Data(contentsOf: jsonURL))
        XCTAssertFalse(export.segments.isEmpty)
        var previousEnd = 0.0
        for segment in export.segments {
            XCTAssertLessThanOrEqual(segment.start, segment.end + 0.01, "segment starts after it ends: \(segment)")
            XCTAssertGreaterThanOrEqual(segment.start, previousEnd - 0.5, "overlapping regression at \(segment)")
            previousEnd = max(previousEnd, segment.end)
        }
        // The synthesized clip is short (< 30 s); nothing may claim timestamps beyond it.
        XCTAssertLessThanOrEqual(previousEnd, 60, "timestamps ran past the audio")
    }

    func testSegmentStartsFollowSpeechAfterLeadingSilence() async throws {
        // Short back-and-forth lines after 6.7 s of silence, like pyannote's sample.wav. WhisperKit prefills every
        // window with <|0.00|>; from timestamp tokens alone this came back as 0-1 s, 1-2 s, 2-3 s cues.
        let lines = ["Hello?", "Oh, hello.", "I didn't know you were there.", "Neither did I.", "Okay, I heard a beep.",
                     "This is Diane in New Jersey.", "I'm Sheila in Texas, originally from Chicago.", "Oh, I'm originally from Chicago also."]
        var inputs: [String] = []
        for (index, line) in lines.enumerated() {
            let url = try say(line, voice: index.isMultiple(of: 2) ? "Daniel" : "Samantha", name: "line\(index).aiff")
            inputs += ["-i", url.path]
        }
        let dialog = scratch.appending(path: "dialog.wav")
        let ffmpeg = try XCTUnwrap(Toolchain.discover().ffmpeg)
        let mix = try await ProcessRunner.run(ffmpeg, arguments: ["-hide_banner", "-y"] + inputs + [
            "-filter_complex", "concat=n=\(lines.count):v=0:a=1,adelay=6700,apad=pad_dur=3", "-ar", "16000", "-ac", "1", dialog.path,
        ])
        XCTAssertEqual(mix.exitCode, 0, "fixture failed: \(mix.stderrTail)")
        var json = options
        json.language = "en"
        json.exports = [.json]
        let outcome = try await transcriber.run(TranscriptionRequest(source: dialog, destinationDirectory: scratch, options: json)) { _ in }
        struct Export: Codable { struct Segment: Codable { let start: Double; let text: String }; let segments: [Segment] }
        let segments = try JSONDecoder().decode(Export.self, from: Data(contentsOf: XCTUnwrap(outcome.outputs.first))).segments
        XCTAssertGreaterThan(segments.count, 2)
        XCTAssertEqual(try XCTUnwrap(segments.first).start, 6.7, accuracy: 0.4, "first cue must start with the speech: \(segments)")
        let wholeSeconds = segments.filter { $0.start == $0.start.rounded() }
        XCTAssertLessThan(wholeSeconds.count, segments.count / 2, "segment starts sit on whole seconds: \(segments.map(\.start))")
    }

    func testContinuousSpeechLosesNoChunk() async throws {
        // ~100 s of speech without pauses: VAD has to cut chunks mid-sentence. With WhisperKit's default
        // first-token threshold such chunks came back empty and 25+ s of speech vanished from the result.
        let phrase = "и вот мы снова обсуждаем как правильно настроить канал чтобы видео набирали просмотры а зрители возвращались каждый день потому что алгоритм любит регулярность и понятную тему без лишних отвлечений"
        let speech = try say(Array(repeating: phrase, count: 10).joined(separator: " "), voice: "Milena", rate: 210, name: "flow.aiff")
        var russian = options
        russian.language = "ru"
        russian.exports = [.json]
        let outcome = try await transcriber.run(TranscriptionRequest(source: speech, destinationDirectory: scratch, options: russian)) { _ in }
        struct Export: Codable { struct Segment: Codable { let start: Double; let end: Double }; let segments: [Segment] }
        let segments = try JSONDecoder().decode(Export.self, from: Data(contentsOf: XCTUnwrap(outcome.outputs.first))).segments
        let ffmpeg = try XCTUnwrap(Toolchain.discover().ffmpeg)
        let probe = try await MediaConverter.probe(speech, ffprobe: MediaConverter.ffprobeNextTo(ffmpeg))
        let duration = try XCTUnwrap(probe.duration)
        let gaps = zip(segments, segments.dropFirst()).map { $1.start - $0.end }
        XCTAssertLessThan(gaps.max() ?? 0, 5, "a chunk of continuous speech is missing")
        XCTAssertGreaterThan(segments.map { $0.end - $0.start }.reduce(0, +), duration * 0.9, "transcript covers too little of \(duration) s")
    }

    func testCancellationLeavesNoFiles() async throws {
        // ~2 minutes of speech: base transcribes several times faster than realtime, so the decode
        // loop must still be running when we cancel right after the first progress report.
        let long = String(repeating: "Nokren converts media files locally and keeps everything on this machine. ", count: 40)
        let speech = try say(long, voice: "Daniel", name: "cancel.aiff")
        let request = TranscriptionRequest(source: speech, destinationDirectory: scratch, options: options)
        let transcriber = self.transcriber!
        let progress = ProgressFlag()
        let task = Task {
            try await transcriber.run(request) { update in
                if update.fraction != nil { progress.seen = true }
            }
        }
        // Wait until decoding has actually started (model loaded, first segment decoded).
        for _ in 0..<600 where !progress.seen {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(progress.seen, "no progress report within 60 s")
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "got \(error)")
        }
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: scratch.path)) ?? []
        XCTAssertEqual(leftovers, ["cancel.aiff"], "stray files after cancellation: \(leftovers)")

        // The next job must not inherit the cancelled run's progress.
        let first = FirstFraction()
        _ = try await transcriber.run(request) { update in if let fraction = update.fraction { first.record(fraction) } }
        XCTAssertLessThan(try XCTUnwrap(first.value), 0.5, "progress after a cancelled run started from stale units")
    }

    func testQueuedJobCancelsWithoutWaitingForTheRunningOne() async throws {
        let long = String(repeating: "Nokren converts media files locally and keeps everything on this machine. ", count: 60)
        let running = TranscriptionRequest(source: try say(long, voice: "Daniel", name: "running.aiff"), destinationDirectory: scratch, options: options)
        let queued = TranscriptionRequest(source: try say("Hello there.", voice: "Daniel", name: "queued.aiff"), destinationDirectory: scratch, options: options)
        let transcriber = self.transcriber!
        let started = ProgressFlag()
        let waiting = ProgressFlag()
        let first = Task { try await transcriber.run(running) { if $0.fraction != nil { started.seen = true } } }
        for _ in 0..<600 where !started.seen { try await Task.sleep(for: .milliseconds(100)) }
        let second = Task { try await transcriber.run(queued) { if $0.phase == "Waiting" { waiting.seen = true } } }
        for _ in 0..<100 where !waiting.seen { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(waiting.seen, "second job never reported waiting for the slot")
        second.cancel()
        do {
            _ = try await second.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "got \(error)")
        }
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: scratch.path)) ?? []
        XCTAssertFalse(leftovers.contains { $0.hasPrefix("queued.") && !$0.hasSuffix(".aiff") }, "cancelled job wrote \(leftovers)")
        XCTAssertFalse(leftovers.contains { $0.hasPrefix("running.") && !$0.hasSuffix(".aiff") }, "queued cancel must not wait for the running job")
        let outcome = try await first.value
        XCTAssertFalse(outcome.outputs.isEmpty)
    }
}

/// Pure exporter checks: no model, always run.
final class TranscriptionExporterTests: XCTestCase {
    func testSubtitleAndJSONExports() throws {
        let segments = [
            TranscriptionSegment(start: 0, end: 2.5, text: "Hello world."),
            TranscriptionSegment(start: 2.5, end: 4, text: "Second line."),
        ]
        let srt = TranscriptionExporter.subtitles(segments, format: .srt)
        XCTAssertTrue(srt.hasPrefix("1\n00:00:00,000 --> 00:00:02,500\nHello world.\n\n2\n"), srt)
        XCTAssertTrue(srt.contains("00:00:02,500 --> 00:00:04,000"), srt)
        let vtt = TranscriptionExporter.subtitles(segments, format: .vtt)
        XCTAssertTrue(vtt.hasPrefix("WEBVTT"), vtt)
        XCTAssertTrue(vtt.contains("00:02.500 --> 00:04.000"), vtt)
        let json = TranscriptionExporter.json(SpeechTranscript(segments: segments, language: "en"), model: "openai_whisper-base")
        XCTAssertTrue(json.contains("\"start\" : 0") || json.contains("\"start\":0") || json.contains("\"start\" : 0.0"), json)
        let txt = TranscriptionExporter.text(segments)
        XCTAssertEqual(txt, "Hello world.\n\nSecond line.\n")
    }

    func testSubtitleCuesStayWellFormed() {
        let segments = [
            TranscriptionSegment(start: 0, end: 1, text: "   "),
            TranscriptionSegment(start: 3725.5, end: 3727.25, text: "Fish & <chips>\n\n--> next"),
        ]
        let srt = TranscriptionExporter.subtitles(segments, format: .srt)
        // Skipped empty segments must not leave a gap in cue numbering; blank lines can't split a cue.
        XCTAssertEqual(srt, "1\n01:02:05,500 --> 01:02:07,250\nFish & <chips>\n--> next\n")
        let vtt = TranscriptionExporter.subtitles(segments, format: .vtt)
        XCTAssertEqual(vtt, "WEBVTT\n\n01:02:05.500 --> 01:02:07.250\nFish &amp; &lt;chips&gt;\n--&gt; next\n")
    }
}

/// Segment text cleanup: no model, always run.
final class TranscriptionTextFilterTests: XCTestCase {
    func testControlTokensAndHallucinatedCreditsAreDropped() {
        XCTAssertEqual(WhisperKitStore.visibleText("<|startoftranscript|><|ru|><|0.00|> Привет, мир.<|2.40|>"), "Привет, мир.")
        XCTAssertEqual(WhisperKitStore.visibleText(" [BLANK_AUDIO] "), "")
        XCTAssertEqual(WhisperKitStore.visibleText("Корректор А.Егорова"), "")
        XCTAssertEqual(WhisperKitStore.visibleText("Редактор субтитров А.Семкин Корректор А.Егорова"), "")
        XCTAssertEqual(WhisperKitStore.visibleText("Редактор субтитров Н.Закомолдина"), "")
        // Real speech that merely mentions the words stays.
        XCTAssertEqual(WhisperKitStore.visibleText("Корректор А.Егорова сказала, что всё готово."), "Корректор А.Егорова сказала, что всё готово.")
        XCTAssertEqual(WhisperKitStore.visibleText("Наш корректор уже в отпуске."), "Наш корректор уже в отпуске.")
    }
}

/// First progress fraction a run reports.
private final class FirstFraction: @unchecked Sendable {
    private let lock = NSLock()
    private var first: Double?
    var value: Double? { lock.withLock { first } }
    func record(_ fraction: Double) { lock.withLock { if first == nil { first = fraction } } }
}

/// Progress seen flag shared with the @Sendable progress callback.
private final class ProgressFlag: @unchecked Sendable {
    var seen = false
}
