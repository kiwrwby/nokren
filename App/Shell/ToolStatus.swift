import SwiftUI

struct ToolStatus: View {
    let name: String
    let detail: String?
    let isReady: Bool

    var body: some View {
        HStack(spacing: Theme.Space.tight + 1) {
            Circle()
                .fill(isReady ? Color.green.opacity(0.8) : Theme.accent)
                .frame(width: 5, height: 5)
            Text(name)
            if let detail {
                Text(detail).foregroundStyle(isReady ? .tertiary : .secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
