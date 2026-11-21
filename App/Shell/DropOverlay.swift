import SwiftUI

/// Appears only while something is dragged over the window: the whole window is the drop target.
struct DropOverlay: View {
    @State private var arrived = false

    var body: some View {
        ZStack {
            Rectangle().fill(.background.opacity(0.82))
            RoundedRectangle(cornerRadius: Theme.Radius.card)
                .strokeBorder(Theme.accent.opacity(0.9), lineWidth: 1.5)
                .background(Theme.accent.opacity(0.05), in: RoundedRectangle(cornerRadius: Theme.Radius.card))
                .padding(Theme.Space.medium)
            VStack(spacing: Theme.Space.small) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Theme.accent)
                    .symbolEffect(.bounce, value: arrived)
                Text("Drop to add")
                    .font(.title3.weight(.semibold))
                Text("Links, images or a folder of images")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .allowsHitTesting(false)
        .onAppear { arrived = true }
        .accessibilityHidden(true)
    }
}
