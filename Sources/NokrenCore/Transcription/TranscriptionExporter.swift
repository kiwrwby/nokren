import Foundation

/// With speaker labels: TXT paragraphs start with "Name: " and run while the speaker does, SRT cues start with
/// "Name: ", VTT cues carry a `<v Name>` voice span, and JSON adds `speaker` to segments plus a `speakers` list.
/// Without them every format is exactly what it was before speaker labels existed.
public enum TranscriptionExporter {
    public static func text(_ segments: [TranscriptionSegment], speakerNames: [String] = []) -> String {
        var paragraphs: [(speaker: Int?, text: String)] = []
        for segment in segments {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if let speaker = segment.speaker, paragraphs.last?.speaker == speaker {
                paragraphs[paragraphs.count - 1].text += " " + text
            } else {
                paragraphs.append((segment.speaker, text))
            }
        }
        return paragraphs.map { paragraph in
            paragraph.speaker.map { "\(SpeakerModel.label($0, names: speakerNames)): \(paragraph.text)" } ?? paragraph.text
        }.joined(separator: "\n\n") + "\n"
    }

    public static func json(_ transcript: SpeechTranscript, model: String, speakerNames: [String] = []) -> String {
        struct Export: Codable {
            struct Segment: Codable {
                let start: Double
                let end: Double
                let text: String
                let language: String?
                let speaker: Int?
            }
            struct Speaker: Codable {
                let id: Int
                let name: String
            }
            let language: String?
            let languageConfidence: Double?
            let model: String
            let segments: [Segment]
            let speakers: [Speaker]?
        }
        let ids = Set(transcript.segments.compactMap(\.speaker)).sorted()
        let export = Export(
            language: transcript.language,
            languageConfidence: transcript.languageConfidence.map { ($0 * 1000).rounded() / 1000 },
            model: model,
            segments: transcript.segments.map { .init(start: $0.start, end: $0.end, text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines),
                                                      language: $0.language, speaker: $0.speaker) },
            speakers: transcript.speakers == nil ? nil : ids.map { .init(id: $0, name: SpeakerModel.label($0, names: speakerNames)) }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(data: (try? encoder.encode(export)) ?? Data(), encoding: .utf8) ?? "{}"
    }

    public static func subtitles(_ segments: [TranscriptionSegment], format: TranscriptionExport, speakerNames: [String] = []) -> String {
        let stamp: (Double) -> String = { time in
            let milliseconds = max(0, Int((time * 1000).rounded()))
            let hours = milliseconds / 3_600_000
            let minutes = milliseconds / 60_000 % 60
            let seconds = milliseconds / 1000 % 60
            let rest = milliseconds % 1000
            let separator = format == .srt ? "," : "."
            let prefix = format == .vtt && hours == 0 ? "" : String(format: "%02d:", hours)
            return "\(prefix)\(String(format: "%02d:%02d", minutes, seconds))\(separator)\(String(format: "%03d", rest))"
        }
        var lines = format == .vtt ? ["WEBVTT", ""] : []
        var cue = 0
        for segment in segments {
            // A blank line ends a cue in both formats, and VTT cue text is HTML-like markup.
            var body = segment.text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: "\n")
            guard !body.isEmpty else { continue }
            let escape = { (text: String) in text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;") }
            if format == .vtt { body = escape(body) }
            if let speaker = segment.speaker {
                let name = SpeakerModel.label(speaker, names: speakerNames)
                body = format == .vtt ? "<v \(escape(name))>\(body)" : "\(name): \(body)"
            }
            cue += 1
            if format == .srt { lines.append("\(cue)") }
            lines.append("\(stamp(segment.start)) --> \(stamp(max(segment.start, segment.end)))")
            lines.append(body)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}
