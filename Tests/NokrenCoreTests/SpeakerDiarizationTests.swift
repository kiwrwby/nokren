import Foundation
import Testing
@testable import NokrenCore

/// Speaker labels without the models: alignment of Whisper's words to SpeakerKit's turns, the exports, saved options.
struct SpeakerDiarizationTests {
    typealias Line = SpeakerAlignment.Line
    typealias Word = SpeakerAlignment.Word

    func words(_ text: String, from start: Double, step: Double = 0.5) -> [Word] {
        text.split(separator: " ").enumerated().map { index, word in
            Word(start: start + Double(index) * step, end: start + Double(index) * step + step * 0.8, text: " " + word)
        }
    }

    @Test func aSegmentIsSplitWhereTheSpeakerChanges() {
        // "Hello there" by cluster 7, "hi" by cluster 3: numbered by who speaks first, not by cluster id.
        let line = Line(start: 0, end: 1.5, text: "Hello there hi", language: "en", words: words("Hello there hi", from: 0))
        let turns = [SpeakerTurn(speaker: 7, start: 0, end: 0.95), SpeakerTurn(speaker: 3, start: 1.0, end: 1.5)]
        let segments = SpeakerAlignment.label([line], turns: turns)
        #expect(segments.map(\.text) == ["Hello there", "hi"])
        #expect(segments.map(\.speaker) == [1, 2])
        #expect(segments.first?.start == 0 && segments.last?.end == 1.5)
        #expect(segments.allSatisfy { $0.language == "en" })
    }

    @Test func noTextIsDroppedWithoutWordTimingsOrOutsideEveryTurn() {
        let lines = [
            Line(start: 0, end: 2, text: "No words here.", language: nil, words: []),
            Line(start: 10, end: 11, text: "Far from any voice.", language: nil, words: words("Far from any voice.", from: 10, step: 0.25)),
        ]
        let segments = SpeakerAlignment.label(lines, turns: [SpeakerTurn(speaker: 0, start: 0.5, end: 1.5)])
        #expect(segments.map(\.text) == ["No words here.", "Far from any voice."])
        // The second line is 8.5 s from the only turn: beyond reach, it inherits the previous speaker.
        #expect(segments.map(\.speaker) == [1, 1])
    }

    @Test func noTurnsMeansNoLabels() {
        let line = Line(start: 0, end: 1, text: "Hello.", language: nil, words: words("Hello.", from: 0))
        #expect(SpeakerAlignment.label([line], turns: []).map(\.speaker) == [nil])
    }

    @Test func overlappingTurnsGiveTheWordToTheLongerOverlap() {
        let turns = [SpeakerTurn(speaker: 1, start: 0, end: 1.0), SpeakerTurn(speaker: 2, start: 0.7, end: 2.0)]
        #expect(SpeakerAlignment.speaker(from: 0.6, to: 1.0, in: turns) == 1)
        #expect(SpeakerAlignment.speaker(from: 0.8, to: 1.6, in: turns) == 2)
        #expect(SpeakerAlignment.speaker(from: 2.5, to: 2.8, in: turns) == 2)
        #expect(SpeakerAlignment.speaker(from: 3.5, to: 3.8, in: turns) == nil)
    }

    @Test func exportsCarrySpeakersAndStayUnchangedWithoutThem() {
        let labelled = [TranscriptionSegment(start: 0, end: 1, text: "Hi.", speaker: 1),
                        TranscriptionSegment(start: 1, end: 2, text: "How are you?", speaker: 1),
                        TranscriptionSegment(start: 2, end: 3, text: "Fine <really>.", speaker: 2)]
        let names = ["Ana", " Bo\nb "]
        #expect(TranscriptionExporter.text(labelled, speakerNames: names) == "Ana: Hi. How are you?\n\nBo b: Fine <really>.\n")
        let srt = TranscriptionExporter.subtitles(labelled, format: .srt, speakerNames: ["Ana"])
        #expect(srt.contains("Ana: Hi.") && srt.contains("\(String(localized: "Speaker 2")): Fine <really>."))
        let vtt = TranscriptionExporter.subtitles(labelled, format: .vtt, speakerNames: ["A<n>a"])
        #expect(vtt.contains("<v A&lt;n&gt;a>Hi.") && vtt.contains("Fine &lt;really&gt;."))
        let json = TranscriptionExporter.json(SpeechTranscript(segments: labelled, language: "en", speakers: 2), model: "m", speakerNames: names)
        #expect(json.contains(#""speaker" : 2"#) && json.contains(#""name" : "Ana""#) && json.contains(#""speakers" : ["#))

        let plain = labelled.map { TranscriptionSegment(start: $0.start, end: $0.end, text: $0.text) }
        #expect(TranscriptionExporter.text(plain) == "Hi.\n\nHow are you?\n\nFine <really>.\n")
        #expect(!TranscriptionExporter.subtitles(plain, format: .srt).contains(":") || !TranscriptionExporter.subtitles(plain, format: .srt).contains("Speaker"))
        let plainJSON = TranscriptionExporter.json(SpeechTranscript(segments: plain, language: "en"), model: "m")
        #expect(!plainJSON.contains("speaker"))
    }

    @Test func savedOptionsWithoutSpeakerFieldsDecodeWithSpeakersOff() throws {
        let old = try JSONDecoder().decode(TranscriptionOptions.self, from: Data(#"{"model":"openai_whisper-base","exports":["txt"]}"#.utf8))
        #expect(!old.identifiesSpeakers && old.speakerCount == nil && old.speakerNames.isEmpty)
        var options = TranscriptionOptions()
        options.identifiesSpeakers = true
        options.speakerCount = 3
        let round = try JSONDecoder().decode(TranscriptionOptions.self, from: JSONEncoder().encode(options))
        #expect(round.identifiesSpeakers && round.speakerCount == 3)
        let outcome = try JSONDecoder().decode(JobOutcome.self, from: Data(#"{"outputs":[],"notes":[]}"#.utf8))
        #expect(outcome.speakers == nil)
    }

    @Test func theSpeakerModelHonoursOfflineAndStaysOutOfTheTranscriptionModels() async throws {
        let store = FileManager.default.temporaryDirectory.appending(path: "nokren-speakers-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: store) }
        await #expect(throws: TranscriptionError.downloadsOff) { try await SpeakerModel.download(store: store, policy: .offline) }
        #expect(!FileManager.default.fileExists(atPath: store.path))
        #expect(!SpeakerModel.isDownloaded(store: store))
        #expect(!TranscriptionModel.isValidName(SpeakerModel.name))
        #expect(throws: TranscriptionError.self) { try TranscriptionModel.delete(SpeakerModel.name, store: store) }
        #expect(throws: TranscriptionError.speakerModelMissing) { try SpeakerModel.delete(store: store) }
    }

    @Test func speakerNamesAreOneShortLine() {
        #expect(SpeakerModel.label(1, names: ["  Alice  "]) == "Alice")
        #expect(SpeakerModel.label(2, names: ["Alice", ""]) == String(localized: "Speaker 2"))
        #expect(SpeakerModel.label(1, names: [String(repeating: "x", count: 100)]).count == 60)
        let flat = SpeakerModel.label(1, names: ["a\u{0}b\r\nc"])
        #expect(flat.allSatisfy { !$0.isNewline })
    }
}
