import SwiftUI

/// Hairline progress bar. Indeterminate phases (merging, probing) get a moving segment, only while they last.
struct ProgressLine: View {
    let fraction: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.fill)
                if let fraction {
                    Capsule()
                        .fill(Theme.accent)
                        .frame(width: max(Theme.Size.progressLine, geometry.size.width * min(1, fraction)))
                } else if reduceMotion {
                    Capsule().fill(Theme.accent.opacity(0.4))
                } else {
                    IndeterminateSegment(width: geometry.size.width)
                }
            }
        }
        .frame(height: Theme.Size.progressLine)
        .clipShape(Capsule())
        .animation(.smooth(duration: 0.3), value: fraction)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue(fraction.map(Formatting.percent) ?? "In progress")
    }
}
