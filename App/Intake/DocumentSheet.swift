import NokrenCore
import SwiftUI

struct DocumentSheet: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    let files: [URL]

    var body: some View {
        @Bindable var store = model.settings
        let options = store.settings.document

        VStack(spacing: 0) {
            SheetHeader(title: title, subtitle: subtitle) {
                Image(systemName: "doc.richtext")
                    .font(.system(size: 30))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            Form {
                Section {
                    Picker("Preset", selection: $store.settings.document.preset) {
                        ForEach(DocumentOptions.Preset.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(options.preset.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if options.preset == .fast {
                        Toggle("Read Scanned Pages with OCR", isOn: $store.settings.document.ocr)
                    }
                } header: {
                    Text("Markdown")
                }
                Section {
                    LabeledContent("Save To") {
                        FolderMenu(folder: store.settings.documentOutputFolder, placeholder: "Next to Originals", allowsPlaceholder: true) {
                            store.settings.documentOutputFolder = $0
                        }
                    }
                } header: {
                    Text("Output")
                } footer: {
                    Text("Converted on this Mac. Originals are never modified and existing files are never overwritten. Pages that couldn't be read are listed, never guessed.")
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            SheetFooter(primaryTitle: files.count == 1 ? String(localized: "Convert") : String(localized: "Convert \(files.count)"),
                        onCancel: model.dismissIntake, onPrimary: { model.startDocumentConversions(files) })
        }
        .frame(width: 520)
        .animation(Theme.motion(reduceMotion), value: options.preset)
    }

    private var title: String {
        files.count == 1 ? files[0].lastPathComponent : String(localized: "\(files.count) PDF Documents")
    }

    private var subtitle: String {
        Formatting.bytes(files.compactMap(OutputFile.size(of:)).reduce(0, +))
    }
}
