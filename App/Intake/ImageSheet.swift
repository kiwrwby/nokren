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
                    ImageFormatControls(options: $store.settings.image)
                }
                Section {
                    ImageSizeControls(options: $store.settings.image)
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
                        onCancel: model.dismissIntake, onPrimary: start) {
                SheetPresetMenu(model: model, inputs: images)
            }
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
