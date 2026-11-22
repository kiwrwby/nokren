import NokrenCore
import SwiftUI

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage("showsMenuBarExtra") private var showsMenuBarExtra = true
    @AppStorage("notifiesOnBackground") private var notifiesOnBackground = true
    @State private var modelBytes: Int64 = 0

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
            Section("Media") {
                LabeledContent("Save to") {
                    FolderMenu(folder: store.settings.mediaOutputFolder, placeholder: "Next to Originals", allowsPlaceholder: true) {
                        store.settings.mediaOutputFolder = $0
                    }
                }
            }
            Section {
                LabeledContent("Save to") {
                    FolderMenu(folder: store.settings.transcriptionOutputFolder, placeholder: "Next to Originals", allowsPlaceholder: true) {
                        store.settings.transcriptionOutputFolder = $0
                    }
                }
                if modelBytes > 0 {
                    LabeledContent("Transcription Models", value: "\(Formatting.bytes(modelBytes)) on this Mac")
                }
            } header: {
                Text("Transcription")
            } footer: {
                Text("Models download only when you ask for them in the Transcribe options.")
            }
            Section {
                LabeledContent("Save to") {
                    FolderMenu(folder: store.settings.documentOutputFolder, placeholder: "Next to Originals", allowsPlaceholder: true) {
                        store.settings.documentOutputFolder = $0
                    }
                }
            } header: {
                Text("Documents")
            } footer: {
                Text("PDF to Markdown runs on this Mac. Converted packages are cached in ~/Library/Caches/Nokren/documents.")
            }
            LinkSettingsSection()
            Section {
                Toggle("Show in menu bar", isOn: $showsMenuBarExtra)
            } header: {
                Text("Menu Bar")
            } footer: {
                Text("Current jobs, speed, quick add and recent results, one click away. Takes effect immediately; the Dock icon stays.")
            }
            Section {
                Toggle("Notify about background jobs", isOn: $notifiesOnBackground)
                    .onChange(of: notifiesOnBackground) { _, on in
                        if on { Notifier.requestAuthorizationIfNeeded() }
                    }
            } header: {
                Text("Notifications")
            } footer: {
                Text("Completion and failure alerts for jobs started from the menu bar or Finder. Delivered quietly unless you allow banners for Nokren in System Settings.")
            }
        }
        .formStyle(.grouped)
        // Walks every file of every model: off the main thread, once per appearance, not per render.
        .task { modelBytes = await Task.detached { TranscriptionModel.diskUsage() }.value }
    }

    private func resetTemplate() {
        model.settings.settings.download.filenameTemplate = DownloadOptions.defaultTemplate
    }
}
