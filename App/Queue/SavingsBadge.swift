import SwiftUI

/// "−82%" when the file got smaller (accent), "+12%" in neutral gray when it grew.
struct SavingsBadge: View {
    let change: Double

    var body: some View {
        let smaller = change < 0
        Text("\(smaller ? "−" : "+")\(Formatting.percent(abs(change)))")
            .font(Theme.label)
            .padding(.horizontal, Theme.Space.tight + 1)
            .padding(.vertical, 1)
            .background(smaller ? Theme.accent.opacity(0.14) : Theme.fill, in: Capsule())
            .foregroundStyle(smaller ? Theme.accent : .secondary)
            .accessibilityLabel(smaller ? "\(Formatting.percent(abs(change))) smaller" : "\(Formatting.percent(change)) larger")
    }
}
