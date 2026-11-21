import Foundation
import NokrenCore

enum Formatting {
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
        if let phase = progress.phase { return phase }
        var parts: [String] = []
        if let done = progress.bytesDone, let total = progress.bytesTotal, total > 1024 {
            parts.append("\(bytes(done)) of \(bytes(total))")
        }
        if let speed = progress.bytesPerSecond { parts.append("\(bytes(Int64(speed)))/s") }
        if let eta = progress.secondsRemaining { parts.append(duration(eta)) }
        if let index = progress.itemIndex, let count = progress.itemCount { parts.append("\(index)/\(count)") }
        return parts.isEmpty ? "Starting" : parts.joined(separator: " · ")
    }

    /// "9.3 MB → 56 KB" for conversions, "474 KB · WEBM" for downloads.
    static func outcome(_ outcome: JobOutcome) -> String {
        if let input = outcome.inputBytes, let output = outcome.outputBytes {
            return "\(bytes(input)) → \(bytes(output))"
        }
        let kinds = Set(outcome.outputs.map { $0.pathExtension.uppercased() }).filter { !$0.isEmpty }.sorted()
        return ([outcome.outputBytes.map(bytes)] + [kinds.isEmpty ? nil : kinds.joined(separator: ", ")])
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    /// Relative size change, nil when it can't be computed.
    static func change(_ outcome: JobOutcome) -> Double? {
        guard let input = outcome.inputBytes, let output = outcome.outputBytes, input > 0 else { return nil }
        return Double(output - input) / Double(input)
    }
}
