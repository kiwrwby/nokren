import SwiftUI

/// Image preview for conversions, a symbol for downloads.
struct TransferGlyph: View {
    let transfer: Transfer
    var size: CGFloat

    var body: some View {
        if let preview = transfer.preview {
            Thumbnail(url: preview, size: size)
        } else {
            Image(systemName: transfer.isDownload ? "arrow.down.circle.fill" : "photo")
                .font(.system(size: size * 0.8))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}
