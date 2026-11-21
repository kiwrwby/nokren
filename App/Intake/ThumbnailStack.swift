import SwiftUI

/// Up to three thumbnails fanned like a stack of prints.
struct ThumbnailStack: View {
    let images: [URL]

    var body: some View {
        let shown = Array(images.prefix(3))
        ZStack {
            ForEach(Array(shown.enumerated().reversed()), id: \.element) { index, url in
                Thumbnail(url: url, size: 36)
                    .rotationEffect(.degrees(shown.count == 1 ? 0 : Double(index) * -6))
                    .offset(x: CGFloat(index) * 5, y: CGFloat(index) * -1)
                    .shadow(color: .black.opacity(0.18), radius: 1.5, y: 1)
            }
        }
        .frame(width: Theme.Size.glyph + 10, height: Theme.Size.glyph + 4)
        .accessibilityHidden(true)
    }
}
