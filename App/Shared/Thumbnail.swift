import QuickLookThumbnailing
import SwiftUI

/// Quick Look thumbnail; decoding happens off the main thread inside QLThumbnailGenerator.
struct Thumbnail: View {
    let url: URL
    var size: CGFloat = 20
    @Environment(\.displayScale) private var displayScale
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Theme.Radius.thumbnail).fill(.quaternary)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.thumbnail))
        .animation(.easeOut(duration: 0.2), value: image != nil)
        .task(id: url) { await load() }
        .accessibilityHidden(true)
    }

    private func load() async {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: displayScale, representationTypes: .thumbnail)
        image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
    }
}
