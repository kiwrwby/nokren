import SwiftUI

/// Image preview for conversions, a symbol for downloads and media jobs.
struct TransferGlyph: View {
    let transfer: Transfer
    var size: CGFloat

    var body: some View {
        if let preview = transfer.preview {
            Thumbnail(url: preview, size: size)
        } else {
            Image(systemName: symbol)
                .font(.system(size: size * 0.8))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }

    private var symbol: String {
        switch transfer.spec {
        case .download: "arrow.down.circle.fill"
        case .convertImage: "photo"
        case .convertMedia(let request): request.options.purpose == .extractAudio ? "waveform" : "film"
        case .transcribe: "captions.bubble"
        case .convertDocument, .fetchDocument: "doc.richtext"
        case .convertArticle: "doc.plaintext"
        }
    }
}
