import NokrenCore
import SwiftUI

struct ImageSheet: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    let images: [URL]

    var body: some View {
        @Bindable var store = model.settings
        let options = store.settings.image

        VStack(spacing: 0) {
            SheetHeader(title: title, subtitle: subtitle) {
                ThumbnailStack(images: images)
            }
            Form {
                Section("Format") {
                    Picker("Preset", selection: $store.settings.image.preset) {
                        Text("Custom").tag(ImagePreset?.none)
                        ForEach(ImagePreset.builtIn) { Text(Self.describe($0)).tag(ImagePreset?.some($0)) }
                    }
                    Picker("Format", selection: $store.settings.image.format) {
                        ForEach(ImageFormat.allCases.filter(\.isAvailable)) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if options.usesQualitySlider {
                        LabeledContent("Quality") {
                            HStack {
                                Slider(value: $store.settings.image.quality, in: 0.1...1, step: 0.01)
                                    .accessibilityValue(Formatting.percent(options.quality))
                                Text(Formatting.percent(options.quality))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 40, alignment: .trailing)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    if options.format.hasLosslessOption {
                        Toggle("Lossless", isOn: $store.settings.image.lossless)
                    }
                }
                Section {
                    Picker("Size", selection: $store.settings.image.maxPixelSize) {
                        Text("Original").tag(Int?.none)
                        ForEach([4096, 2560, 2048, 1600, 1080, 640], id: \.self) { Text("Longest Side \($0) px").tag(Int?.some($0)) }
                    }
                    Toggle("Remove Location & Camera Info", isOn: $store.settings.image.stripsMetadata)
                    LabeledContent("Save To") {
                        FolderMenu(folder: store.settings.imageOutputFolder, placeholder: "Next to Originals", allowsPlaceholder: true) {
                            store.settings.imageOutputFolder = $0
                        }
                    }
                } header: {
                    Text("Output")
                } footer: {
                    Text("Originals are never modified. Existing files are never overwritten.")
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            SheetFooter(primaryTitle: images.count == 1 ? String(localized: "Convert") : String(localized: "Convert \(images.count)"),
                        onCancel: model.dismissIntake, onPrimary: start)
        }
        .frame(width: 520)
        .animation(Theme.motion(reduceMotion), value: options.usesQualitySlider)
    }

    private var title: String {
        images.count == 1 ? images[0].lastPathComponent : String(localized: "\(images.count) Images")
    }

    private var subtitle: String {
        let total = images.compactMap(OutputFile.size(of:)).reduce(0, +)
        let kinds = Set(images.map { $0.pathExtension.uppercased() }).sorted().prefix(4).joined(separator: ", ")
        return "\(Formatting.bytes(total)) · \(kinds)"
    }

    static func describe(_ preset: ImagePreset) -> String {
        let o = preset.options
        var parts = [o.format.displayName]
        if !o.format.isAlwaysLossless { parts.append(Formatting.percent(o.quality)) }
        if let size = o.maxPixelSize { parts.append("\(size) px") }
        return "\(preset.name) — \(parts.joined(separator: ", "))"
    }

    private func start() {
        model.startConversions(images)
    }
}
