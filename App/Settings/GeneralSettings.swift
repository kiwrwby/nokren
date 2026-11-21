import NokrenCore
import SwiftUI

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var store = model.settings
        Form {
            Section {
                LabeledContent("Save to") {
                    FolderMenu(folder: store.settings.downloadFolder) { picked in
                        if let picked { store.settings.downloadFolder = picked }
                    }
                }
                LabeledContent("File name") {
                    VStack(alignment: .trailing, spacing: Theme.Space.tight) {
                        TextField("File name", text: $store.settings.download.filenameTemplate)
                            .font(.body.monospaced())
                            .multilineTextAlignment(.trailing)
                            .labelsHidden()
                        if store.settings.download.filenameTemplate != DownloadOptions.defaultTemplate {
                            Button("Reset", action: resetTemplate)
                                .buttonStyle(.link)
                                .font(.caption)
                        }
                    }
                }
                LabeledContent("Subtitle languages") {
                    TextField("Subtitle languages", text: $store.settings.download.subtitleLanguages)
                        .font(.body.monospaced())
                        .multilineTextAlignment(.trailing)
                        .labelsHidden()
                }
            } header: {
                Text("Downloads")
            } footer: {
                Text("File names use yt-dlp templates. “/” creates subfolders, e.g. %(uploader)s/%(title)s.%(ext)s")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Images") {
                LabeledContent("Save to") {
                    FolderMenu(folder: store.settings.imageOutputFolder, placeholder: "Next to Originals", allowsPlaceholder: true) {
                        store.settings.imageOutputFolder = $0
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func resetTemplate() {
        model.settings.settings.download.filenameTemplate = DownloadOptions.defaultTemplate
    }
}
