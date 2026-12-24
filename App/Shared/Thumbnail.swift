import QuickLookThumbnailing
import SwiftUI

struct Thumbnail: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let url: URL
    var size: CGFloat = 20
    @Environment(\.displayScale) private var displayScale
    @State private var preview: QLThumbnailRepresentation?

    var body: some View {
        ZStack {
            if preview?.type != .icon {
                RoundedRectangle(cornerRadius: Theme.Radius.thumbnail).fill(.quaternary)
            }
            if let preview {
                Image(nsImage: preview.nsImage)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.thumbnail))
        .animation(Theme.motion(reduceMotion), value: preview != nil)
        .task(id: url) { await load() }
        .accessibilityHidden(true)
    }

    private func load() async {
        // Folders and some text formats (SRT) have no thumbnail; `.all` falls back to the file's icon.
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: displayScale, representationTypes: .all)
        preview = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
    }
}
