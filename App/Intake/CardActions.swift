import SwiftUI

/// Footer buttons shared by every intake card.
struct CardActions: View {
    let primaryTitle: String
    var isPrimaryEnabled = true
    let onCancel: () -> Void
    let onPrimary: () -> Void

    var body: some View {
        Button(action: onCancel) {
            HStack(spacing: Theme.Space.tight + 2) {
                Text("Cancel")
                Keycap("esc")
            }
        }
        .buttonStyle(.pill)
        .keyboardShortcut(.cancelAction)

        Button(action: onPrimary) {
            HStack(spacing: Theme.Space.tight + 2) {
                Text(primaryTitle)
                Image(systemName: "return")
                    .font(.caption.weight(.bold))
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.primary)
        .keyboardShortcut(.defaultAction)
        .disabled(!isPrimaryEnabled)
    }
}
