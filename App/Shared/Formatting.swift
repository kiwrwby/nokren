import Foundation
import NokrenCore

enum Formatting {
    /// What a link field will skip, from `InputClassifier.scan`. The first few words are enough to recognize the typo.
    static func notLinks(_ skipped: [String]) -> String {
        let shown = skipped.prefix(3).map { $0.count > 40 ? $0.prefix(39) + "…" : $0 }
        let list = shown.joined(separator: ", ") + (skipped.count > shown.count ? ", …" : "")
        return String(localized: "Not recognized as a link: \(list)")
    }

    static func bytes(_ value: Int64) -> String {
        value.formatted(.byteCount(style: .file, spellsOutZero: false))
    }

    static func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    static func duration(_ seconds: Int) -> String {
        seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// "42% · 3.1 MB of 12 MB · 2.4 MB/s · 0:12" while transferring, the phase name otherwise.
    static func progress(_ progress: JobProgress) -> String {
        if let phase = progress.phase { return Self.phase(phase) }
        var parts: [String] = []
        if let done = progress.bytesDone, let total = progress.bytesTotal, total > 1024 {
            parts.append(String(localized: "\(bytes(done)) of \(bytes(total))"))
        }
        if let speed = progress.bytesPerSecond, speed > 0 { parts.append("\(bytes(Int64(speed)))/s") }
        if let eta = progress.secondsRemaining { parts.append(duration(eta)) }
        if let index = progress.itemIndex, let count = progress.itemCount { parts.append("\(index)/\(count)") }
        return parts.isEmpty ? String(localized: "Starting") : parts.joined(separator: " · ")
    }

    static func outcome(_ outcome: JobOutcome) -> String {
        if let input = outcome.inputBytes, let output = outcome.outputBytes {
            // Right to left, "A → B" shows as "B → A": the arrow has to point the way the text reads.
            let arrow = Locale.current.language.characterDirection == .rightToLeft ? "←" : "→"
            return "\(bytes(input)) \(arrow) \(bytes(output))"
        }
        let kinds = Set(outcome.outputs.map { $0.pathExtension.uppercased() }).filter { !$0.isEmpty }.sorted()
        return ([outcome.outputBytes.map(bytes)] + [kinds.isEmpty ? nil : kinds.joined(separator: ", ")])
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    static func change(_ outcome: JobOutcome) -> Double? {
        guard let input = outcome.inputBytes, let output = outcome.outputBytes, input > 0 else { return nil }
        return Double(output - input) / Double(input)
    }

    /// Progress phases are fixed English names set in NokrenCore ("Loading Model"); the catalog has their translations
    /// under the same keys, so the app shows them in the user's language while the CLI keeps English.
    static func phase(_ phase: String) -> String {
        String(localized: String.LocalizationValue(phase))
    }
}
