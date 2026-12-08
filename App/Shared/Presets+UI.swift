import NokrenCore
import SwiftUI

extension OperationPreset.Step {
    var title: String {
        switch self {
        case .convertImage: String(localized: "Convert Image")
        case .convertMedia(let options): options.purpose == .extractAudio ? String(localized: "Extract Audio") : String(localized: "Convert Video")
        case .transcribe: String(localized: "Transcribe")
        case .convertDocument: String(localized: "Convert to Markdown")
        }
    }

    var symbol: String {
        switch self {
        case .convertImage: "photo"
        case .convertMedia(let options): options.purpose == .extractAudio ? "waveform" : "film"
        case .transcribe: "captions.bubble"
        case .convertDocument: "doc.richtext"
        }
    }

    /// The options that tell two presets of the same step apart.
    var summary: String {
        switch self {
        case .convertImage(let options):
            var parts = [options.format.displayName]
            if options.usesQualitySlider { parts.append(Formatting.percent(options.quality)) }
            if let size = options.maxPixelSize { parts.append("\(size) px") }
            return parts.joined(separator: ", ")
        case .convertMedia(let options):
            if options.purpose == .extractAudio { return options.audioFormat.fileExtension.uppercased() }
            return ([options.container.rawValue.uppercased(), options.codec.displayName] + (options.maxHeight.map { ["\($0)p"] } ?? []))
                .joined(separator: ", ")
        case .transcribe(let options):
            return TranscriptionExport.allCases.filter(options.exports.contains).map { $0.rawValue.uppercased() }.joined(separator: ", ")
        case .convertDocument(let options):
            return options.preset.displayName
        }
    }
}

extension OperationPreset {
    /// "Extract Audio (M4A) › Transcribe (TXT, SRT)"; `›` mirrors in right-to-left text.
    var summary: String {
        steps.map { "\($0.title) (\($0.summary))" }.joined(separator: " › ")
    }

    var symbol: String {
        steps.count > 1 ? "square.stack.3d.down.right" : steps.first?.symbol ?? "square.stack"
    }
}

/// The presets that take `inputs`, as menu items; empty when none does.
struct PresetMenuItems: View {
    let model: AppModel
    let inputs: [URL]
    var background = false
    var after: () -> Void = {}

    var body: some View {
        ForEach(model.presets(for: inputs)) { preset in
            Button(preset.name, systemImage: preset.symbol) {
                model.apply(preset, to: inputs, background: background)
                after()
            }
            .help(preset.summary)
        }
    }
}

/// The intake sheets' way to run a preset instead of the sheet's options.
struct SheetPresetMenu: View {
    let model: AppModel
    let inputs: [URL]

    var body: some View {
        if !model.presets(for: inputs).isEmpty {
            Menu("Apply Preset", systemImage: "square.stack") {
                PresetMenuItems(model: model, inputs: inputs, after: model.dismissIntake)
            }
            .buttonStyle(.glass)
            .fixedSize()
        }
    }
}
