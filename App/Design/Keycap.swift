import SwiftUI

/// Keyboard hint drawn like a physical key. Decorative: the shortcut itself is announced by the control it sits on.
struct Keycap: View {
    let key: String

    init(_ key: String) { self.key = key }

    var body: some View {
        Text(key)
            .font(Theme.label)
            .foregroundStyle(.secondary)
            .padding(.horizontal, Theme.Space.tight + 1)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Theme.keyStroke, lineWidth: 1)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 4))
            )
            .accessibilityHidden(true)
    }
}
