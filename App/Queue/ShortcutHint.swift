import SwiftUI

struct ShortcutHint: View {
    let key: String
    let action: String

    var body: some View {
        HStack(spacing: Theme.Space.tight + 1) {
            Keycap(key)
            Text(action)
                .font(Theme.label)
                .foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(action): \(key)")
    }
}
