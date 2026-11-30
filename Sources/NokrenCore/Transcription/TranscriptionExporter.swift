import Foundation

public enum TranscriptionExporter {
    public static func text(_ segments: [TranscriptionSegment]) -> String {
        segments.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n") + "\n"
    }

    public static func json(_ transcript: SpeechTranscript, model: String) -> String {
        struct Export: Codable {
            struct Segment: Codable {
                let start: Double
                let end: Double
                let text: String
                let language: String?
            }
            let language: String?
            let languageConfidence: Double?
            let model: String
            let segments: [Segment]
        }
        let export = Export(
            language: transcript.language,
            languageConfidence: transcript.languageConfidence.map { ($0 * 1000).rounded() / 1000 },
            model: model,
            segments: transcript.segments.map { .init(start: $0.start, end: $0.end, text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines), language: $0.language) }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(data: (try? encoder.encode(export)) ?? Data(), encoding: .utf8) ?? "{}"
    }

    public static func subtitles(_ segments: [TranscriptionSegment], format: TranscriptionExport) -> String {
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
            if format == .vtt {
                body = body.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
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
