import SwiftUI

struct ProgressCell: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let transfer: Transfer

    var body: some View {
        HStack(spacing: Theme.Space.small) {
            if transfer.status == .active, transfer.fraction == nil {
                ProgressView()
                    .progressViewStyle(.linear)
            } else {
                ProgressView(value: transfer.fraction ?? 0)
                    .progressViewStyle(.linear)
                    .tint(transfer.status == .failed ? Theme.failure : nil)
            }
            Text(transfer.fraction.map(Formatting.percent) ?? "")
                .foregroundStyle(.secondary)
                .frame(width: 38, alignment: .trailing)
        }
        .controlSize(.small)
        .animation(Theme.motion(reduceMotion), value: transfer.fraction)
        // The table reuses its cells: without this, a filter change slides the bar from the previous row's value.
        .id(transfer.id)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progress")
        .accessibilityValue(transfer.fraction.map(Formatting.percent) ?? String(localized: "Not started"))
    }
}
