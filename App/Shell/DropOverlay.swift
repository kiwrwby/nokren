import SwiftUI

struct DropOverlay: View {
    @State private var arrived = false

    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.1))
            VStack(spacing: Theme.Space.small) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.tint)
                    .symbolEffect(.bounce, value: arrived)
                Text("Drop to Add")
                    .font(.title2)
                    .bold()
                Text("Links, images, media, PDFs or folders")
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 48)
            .padding(.vertical, 36)
            .glassEffect(.regular.tint(Color.accentColor.opacity(0.15)), in: .rect(cornerRadius: Theme.Radius.panel))
        }
        .allowsHitTesting(false)
        .onAppear { arrived = true }
        .accessibilityHidden(true)
    }
}
