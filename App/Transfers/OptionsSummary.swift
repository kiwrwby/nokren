import NokrenCore
import SwiftUI

struct OptionsSummary: View {
    let spec: JobSpec

    var body: some View {
        switch spec {
        case .download(let request):
            let options = request.options
            LabeledContent("Type", value: options.mode == .video ? String(localized: "Video") : String(localized: "Audio"))
            if options.mode == .video {
                LabeledContent("Quality", value: options.maxHeight.map { String(localized: "Up to \($0)p") } ?? String(localized: "Best"))
            } else {
                LabeledContent("Format", value: options.audioFormat == .original ? String(localized: "Original") : options.audioFormat.rawValue.uppercased())
            }
            LabeledContent("Save To", value: request.destination.lastPathComponent)
        case .convertImage(let request):
            let options = request.options
            LabeledContent("Format", value: options.format.displayName)
            if options.usesQualitySlider {
                LabeledContent("Quality", value: Formatting.percent(options.quality))
            }
            LabeledContent("Size", value: options.maxPixelSize.map { "≤ \($0) px" } ?? String(localized: "Original"))
            LabeledContent("Metadata", value: options.stripsMetadata ? String(localized: "Stripped") : String(localized: "Kept"))
        case .convertMedia(let request):
            let options = request.options
            switch options.purpose {
            case .extractAudio:
                LabeledContent("Audio", value: options.audioFormat.fileExtension.uppercased())
                if case .kilobitsPerSecond(let kbps) = options.audioQuality, !options.audioFormat.isLossless {
                    LabeledContent("Quality", value: "\(kbps) kb/s")
                }
                LabeledContent("Mode", value: options.copyAudioWhenPossible ? String(localized: "Copy or Re-encode") : String(localized: "Re-encode"))
            case .convertVideo:
                LabeledContent("Container", value: options.container.rawValue.uppercased())
                LabeledContent("Codec", value: options.codec.displayName)
                LabeledContent("Quality", value: options.videoQuality.displayName)
                LabeledContent("Size", value: options.maxHeight.map { "≤ \($0)p" } ?? String(localized: "Original"))
            }
        case .transcribe(let request):
            let options = request.options
            LabeledContent("Model", value: TranscriptionModel.catalog.first { $0.name == options.model }?.displayName ?? options.model)
            LabeledContent("Language", value: options.language == TranscriptionLanguages.automatic
                           ? String(localized: "Detected") : TranscriptionLanguages.name(of: options.language))
            if options.translatesToEnglish { LabeledContent("Output", value: String(localized: "English Translation")) }
            LabeledContent("Formats", value: options.exports.sorted { $0.rawValue < $1.rawValue }.map { $0.rawValue.uppercased() }.joined(separator: ", "))
        case .convertDocument(let request):
            LabeledContent("Preset", value: request.options.preset.displayName)
            if request.options.preset == .fast {
                LabeledContent("OCR", value: request.options.ocr ? "Pages Without Text" : "Off")
            }
        case .fetchDocument(let request):
            LabeledContent("Preset", value: request.options.preset.displayName)
            if request.options.preset == .fast {
                LabeledContent("OCR", value: request.options.ocr ? "Pages Without Text" : "Off")
            }
        case .convertArticle:
            LabeledContent("Format", value: "Markdown")
        }
    }
}
