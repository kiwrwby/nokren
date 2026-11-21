import SwiftUI

struct ProgressCell: View {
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
                .contentTransition(.numericText(value: transfer.fraction ?? 0))
        }
        .controlSize(.small)
        .animation(.smooth(duration: 0.3), value: transfer.fraction)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progress")
        .accessibilityValue(transfer.fraction.map(Formatting.percent) ?? "Not started")
    }
}
