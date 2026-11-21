import SwiftUI

/// Uppercase monospaced section marker, e.g. "QUEUE · 2".
struct SectionLabel<Trailing: View>: View {
    let title: String
    let count: Int?
    @ContentBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: Theme.Space.small) {
            Text(title.uppercased())
                .tracking(0.8)
            if let count {
                Text("\(count)")
                    .contentTransition(.numericText(value: Double(count)))
                    .foregroundStyle(.tertiary)
            }
            Rectangle()
                .fill(Theme.hairline)
                .frame(height: 1)
            trailing
        }
        .font(Theme.label)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

extension SectionLabel where Trailing == EmptyView {
    init(title: String, count: Int? = nil) {
        self.init(title: title, count: count) { EmptyView() }
    }
}
