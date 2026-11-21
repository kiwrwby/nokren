import SwiftUI

/// "2 active" while anything runs.
struct ActivityChip: View {
    let count: Int

    var body: some View {
        HStack(spacing: Theme.Space.tight + 1) {
            Circle().fill(Theme.accent).frame(width: 6, height: 6)
            Text("\(count) active")
                .contentTransition(.numericText(value: Double(count)))
        }
        .font(Theme.label)
        .foregroundStyle(.secondary)
        .padding(.horizontal, Theme.Space.small)
        .animation(.smooth(duration: 0.2), value: count)
    }
}
