import SwiftUI

struct Wordmark: View {
    var body: some View {
        HStack(spacing: Theme.Space.small - 2) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Theme.accent)
                .frame(width: 7, height: 7)
            Text("nokren")
                .font(.system(.headline, design: .monospaced))
                .tracking(-0.3)
        }
        .padding(.horizontal, Theme.Space.tight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Nokren")
    }
}
