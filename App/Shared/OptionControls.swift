import NokrenCore
import SwiftUI

// The option controls of each operation, shared by its intake sheet (bound to the saved settings) and the preset
// editor (bound to a preset's step), so both offer the same choices.
//
// A control that doesn't apply is disabled, not removed: a sheet is centered in its window and SwiftUI doesn't animate its
// height, so a missing row makes the whole sheet jump under the pointer.

struct ImageFormatControls: View {
    @Binding var options: ImageConversionOptions

    var body: some View {
        Picker("Preset", selection: $options.preset) {
            Text("Custom").tag(ImagePreset?.none)
            ForEach(ImagePreset.builtIn) { Text(ImageSheet.describe($0)).tag(ImagePreset?.some($0)) }
        }
        Picker("Format", selection: $options.format) {
            ForEach(ImageFormat.allCases.filter(\.isAvailable)) { Text($0.displayName).tag($0) }
        }
        .segmentedIfFits()
        .labelsHidden()
        LabeledContent("Quality") {
            HStack {
                Slider(value: $options.quality, in: 0.1...1, step: 0.01)
                    .accessibilityValue(Formatting.percent(options.quality))
                Text(Formatting.percent(options.quality))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
        .disabled(!options.usesQualitySlider)
        Toggle("Lossless", isOn: options.format.hasLosslessOption ? $options.lossless : .constant(options.format.isAlwaysLossless))
            .disabled(!options.format.hasLosslessOption)
    }
}

struct ImageSizeControls: View {
    @Binding var options: ImageConversionOptions

    var body: some View {
        Picker("Size", selection: $options.maxPixelSize) {
            Text("Original").tag(Int?.none)
            ForEach([4096, 2560, 2048, 1600, 1080, 640], id: \.self) { Text("Longest Side \($0) px").tag(Int?.some($0)) }
        }
        Toggle("Remove Location & Camera Info", isOn: $options.stripsMetadata)
    }
}

struct AudioOptionsControls: View {
    @Binding var options: MediaConversionOptions

    var body: some View {
        Picker("Format", selection: $options.audioFormat) {
            ForEach(MediaConversionOptions.AudioFormat.allCases) { Text($0.fileExtension.uppercased()).tag($0) }
        }
        .segmentedIfFits()
        .labelsHidden()
        LabeledContent("Quality") {
            HStack {
                Slider(value: $options.audioKilobitsPerSecond, in: 96...320, step: 32)
                    .accessibilityValue("\(Int(options.audioKilobitsPerSecond)) kb/s")
                Text("\(Int(options.audioKilobitsPerSecond)) kb/s")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 64, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
        .disabled(options.audioFormat.isLossless)
        Toggle("Copy Without Re-encoding", isOn: $options.copyAudioWhenPossible)
    }
}

struct VideoOptionsControls: View {
    @Binding var options: MediaConversionOptions

    var body: some View {
        Picker("Container", selection: $options.container) {
            ForEach(MediaConversionOptions.VideoContainer.allCases) { Text($0.rawValue.uppercased()).tag($0) }
        }
        .segmentedIfFits()
        .labelsHidden()
        Picker("Codec", selection: $options.codec) {
            ForEach(codecChoices, id: \.self) { Text($0.displayName).tag($0) }
        }
        // The same choice `MediaConverter.effectiveCodec` makes; without it the picker shows nothing after WEBM.
        .onChange(of: options.container, initial: true) {
            if !options.codec.containers.contains(options.container), let first = codecChoices.first { options.codec = first }
        }
        Picker("Quality", selection: $options.videoQuality) {
            ForEach(MediaConversionOptions.VideoQuality.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        .segmentedIfFits()
        .labelsHidden()
        Picker("Size", selection: $options.maxHeight) {
            Text("Original").tag(Int?.none)
            ForEach([2160, 1440, 1080, 720, 480], id: \.self) { Text("\($0)p").tag(Int?.some($0)) }
        }
        Toggle("Copy Video Without Re-encoding", isOn: $options.copyVideoWhenPossible)
            .disabled(options.maxHeight != nil)
    }

    /// WebM only carries VP8/VP9/AV1, so the codec picker follows the container.
    private var codecChoices: [MediaConversionOptions.VideoCodec] {
        MediaConversionOptions.VideoCodec.allCases.filter { $0.containers.contains(options.container) }
    }
}

struct DocumentOptionsControls: View {
    @Binding var options: DocumentOptions

    var body: some View {
        Picker("Preset", selection: $options.preset) {
            ForEach(DocumentOptions.Preset.allCases) { Text($0.displayName).tag($0) }
        }
        .segmentedIfFits()
        .labelsHidden()
        // As tall as the longest summary.
        ZStack(alignment: .topLeading) {
            ForEach(DocumentOptions.Preset.allCases) { preset in
                Text(preset.summary)
                    .opacity(preset == options.preset ? 1 : 0)
                    .accessibilityHidden(preset != options.preset)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        Toggle("Read Scanned Pages with OCR", isOn: options.preset == .fast ? $options.ocr : .constant(true))
            .disabled(options.preset != .fast)
    }
}

/// Model, language, advanced options, speakers and formats. Speaker names belong to one batch of recordings, so a
/// preset never stores them.
struct TranscriptionOptionsControls: View {
    @Binding var options: TranscriptionOptions

    var body: some View {
        let multilingual = options.model == TranscriptionModel.automatic || TranscriptionModel.isMultilingual(options.model)
        TranscriptionModelPicker(name: $options.model)
        LanguagePicker(code: $options.language, multilingual: multilingual)
        TranscriptionAdvancedOptions(options: $options, multilingual: multilingual)
        Toggle("Identify Speakers", isOn: $options.identifiesSpeakers)
        if options.identifiesSpeakers {
            SpeakerCountPicker(count: $options.speakerCount)
        }
        LabeledContent("Formats") {
            HStack(spacing: Theme.Space.medium) {
                ForEach(TranscriptionExport.allCases) { format in
                    Toggle(format.rawValue.uppercased(), isOn: Binding(
                        get: { options.exports.contains(format) },
                        // At least one format stays on.
                        set: { on in
                            if on { options.exports.insert(format) } else if options.exports.count > 1 { options.exports.remove(format) }
                        }
                    ))
                    .toggleStyle(.checkbox)
                }
            }
        }
    }
}
