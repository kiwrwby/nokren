import NokrenCore
import SwiftUI

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage("showsMenuBarExtra") private var showsMenuBarExtra = true
    @AppStorage("notifiesOnBackground") private var notifiesOnBackground = true
    @State private var modelBytes: Int64 = -1
    @State private var cacheBytes: Int64 = -1
    @State private var cachePackages = 0
    @State private var confirmClearCache = false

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
                Text("File names use yt-dlp templates. “/” creates subfolders, e.g. \("%(uploader)s/%(title)s.%(ext)s")")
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
                ForEach(TranscriptionModel.catalog) { item in
                    ModelDownloadRow(name: item.name, title: item.displayName)
                }
                LabeledContent("Space Used", value: modelBytes < 0 ? "…" : modelBytes == 0 ? String(localized: "Empty")
                               : String(localized: "\(Formatting.bytes(modelBytes)) on this Mac"))
            } header: {
                Text("Transcription")
            } footer: {
                Text("Models download from huggingface.co only when you press Download. Transcription itself runs on this Mac and never goes online.")
            }
            Section {
                LabeledContent("Save to") {
                    FolderMenu(folder: store.settings.documentOutputFolder, placeholder: "Next to Originals", allowsPlaceholder: true) {
                        store.settings.documentOutputFolder = $0
                    }
                }
                LabeledContent("Cache", value: cacheLabel)
                Picker("Keep At Most", selection: $store.settings.documentCache.limitBytes) {
                    Text("500 MB").tag(500_000_000)
                    Text("1 GB").tag(1_000_000_000)
                    Text("2 GB").tag(2_000_000_000)
                    Text("5 GB").tag(5_000_000_000)
                    Text("Unlimited").tag(0)
                }
                Picker("Remove Unused After", selection: $store.settings.documentCache.maxAgeDays) {
                    Text("1 Week").tag(7)
                    Text("30 Days").tag(30)
                    Text("90 Days").tag(90)
                    Text("Never").tag(0)
                }
                HStack {
                    Spacer()
                    Button("Clear Now", role: .destructive) { confirmClearCache = true }
                        .disabled(cachePackages == 0)
                }
                .confirmationDialog("Clear the converted document cache? Originals and converted files are never touched.", isPresented: $confirmClearCache, titleVisibility: .visible) {
                    Button("Clear Cache", role: .destructive) { Task { await clearCache() } }
                    Button("Cancel", role: .cancel) {}
                }
            } header: {
                Text("Documents")
            } footer: {
                Text("PDF to Markdown runs on this Mac. Converted packages are cached in ~/Library/Caches/Nokren/documents. The least recently used are removed to stay under the limit; documents in use are never removed.")
            }
            LinkSettingsSection()
            BrowserExtensionSettingsSection()
            Section {
                HStack {
                    Spacer()
                    // System Settings › General › Login Items & Extensions, at Sharing; there is no API to turn it on.
                    Button("Open Extension Settings…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=com.apple.share-services")!)
                    }
                }
            } header: {
                Text("Share Menu")
            } footer: {
                Text("Send images, audio, video, PDFs and web links to Nokren from the Share menu of any app. macOS adds new share extensions turned off: turn Nokren on in the extension settings, or in the list of extensions at the end of a Share menu.")
            }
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
            Section {
                Text("Nokren is free for everyone, with every feature included. No ads, accounts, subscriptions or tracking.")
                    .foregroundStyle(.secondary)
                if model.supportURL != nil {
                    LabeledContent("If Nokren is useful to you") {
                        Button("Support Development…") { model.supportDevelopment() }
                    }
                }
            } header: {
                Text("Support Nokren")
            }
        }
        .formStyle(.grouped)
        // Walks every model file: off the main thread, and only when a download starts or ends.
        .task(id: model.modelDownloads.keys.sorted()) { modelBytes = await Task.detached { TranscriptionModel.diskUsage() }.value }
        .task { await refreshCache() }
        // A lower limit takes effect now, not after the next conversion.
        .onChange(of: store.settings.documentCache) { _, policy in
            Task {
                _ = await Task.detached(priority: .utility) { DocumentCache.applyPolicy(policy) }.value
                await refreshCache()
            }
        }
    }

    private var cacheLabel: String {
        if cacheBytes < 0 { return "…" }
        let size = Formatting.bytes(cacheBytes)
        return switch cachePackages {
        case 0: String(localized: "Empty")
        case 1: String(localized: "\(size) · 1 document")
        default: String(localized: "\(size) · \(cachePackages) documents")
        }
    }

    private func refreshCache() async {
        let entries = await Task.detached { DocumentCache.entries() }.value
        cacheBytes = entries.reduce(0) { $0 + $1.bytes }
        cachePackages = entries.count
    }

    private func clearCache() async {
        _ = await Task.detached { DocumentCache.clear() }.value
        await refreshCache()
    }

    private func resetTemplate() {
        model.settings.settings.download.filenameTemplate = DownloadOptions.defaultTemplate
    }
}
