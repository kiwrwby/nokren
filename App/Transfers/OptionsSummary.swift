import NokrenCore
import SwiftUI

/// The settings a transfer ran with, as labeled rows.
struct OptionsSummary: View {
    let spec: JobSpec

    var body: some View {
        switch spec {
        case .download(let request):
            let options = request.options
            LabeledContent("Type", value: options.mode == .video ? "Video" : "Audio")
            if options.mode == .video {
                LabeledContent("Quality", value: options.maxHeight.map { "Up to \($0)p" } ?? "Best")
            } else {
                LabeledContent("Format", value: options.audioFormat == .original ? "Original" : options.audioFormat.rawValue.uppercased())
            }
            LabeledContent("Save To", value: request.destination.lastPathComponent)
        case .convertImage(let request):
            let options = request.options
            LabeledContent("Format", value: options.format.displayName)
            if options.usesQualitySlider {
                LabeledContent("Quality", value: Formatting.percent(options.quality))
            }
            LabeledContent("Size", value: options.maxPixelSize.map { "≤ \($0) px" } ?? "Original")
            LabeledContent("Metadata", value: options.stripsMetadata ? "Stripped" : "Kept")
        }
    }
}
