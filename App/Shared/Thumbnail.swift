import QuickLookThumbnailing
import SwiftUI

struct Thumbnail: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        .animation(Theme.motion(reduceMotion), value: image != nil)
        .task(id: url) { await load() }
        .accessibilityHidden(true)
    }

    private func load() async {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: displayScale, representationTypes: .thumbnail)
        image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
    }
}
