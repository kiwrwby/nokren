import NokrenCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            ToolsSettings()
                .tabItem { Label("Tools", systemImage: "wrench.and.screwdriver") }
        }
        .frame(width: 520)
        .scenePadding()
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var store = model.settings
        Form {
            Section("Downloads") {
                LabeledContent("Save to") {
                    FolderButton(url: store.settings.downloadFolder) { store.settings.downloadFolder = $0 }
                }
                TextField("File name", text: $store.settings.download.filenameTemplate)
                    .font(.body.monospaced())
                Text("yt-dlp output template. Use “/” for subfolders, e.g. %(uploader)s/%(title)s.%(ext)s")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Reset Template") { store.settings.download.filenameTemplate = DownloadOptions.defaultTemplate }
                    .disabled(store.settings.download.filenameTemplate == DownloadOptions.defaultTemplate)
                TextField("Subtitle languages", text: $store.settings.download.subtitleLanguages)
                    .font(.body.monospaced())
            }
            Section("Images") {
                LabeledContent("Save to") {
                    HStack {
                        if let folder = store.settings.imageOutputFolder {
                            FolderButton(url: folder) { store.settings.imageOutputFolder = $0 }
                            Button("Use Original Folder") { store.settings.imageOutputFolder = nil }
                        } else {
                            Text("Next to originals").foregroundStyle(.secondary)
                            Button("Choose…") {
                                if let folder = chooseFolder(startingAt: nil) { store.settings.imageOutputFolder = folder }
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct ToolsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var ytdlpVersion: String?

    var body: some View {
        let tools = model.toolchain
        Form {
            Section {
                LabeledContent("yt-dlp") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(tools.ytdlp == nil ? "Not installed" : (ytdlpVersion ?? "…"))
                            .monospacedDigit()
                        if let path = tools.ytdlp?.path {
                            Text(path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
                HStack {
                    if case .failed(let message) = model.toolInstall {
                        Text(message).font(.caption).foregroundStyle(.red)
                    }
                    Spacer()
                    if model.toolInstall == .installing {
                        ProgressView().controlSize(.small)
                    }
                    Button(isManaged(tools.ytdlp) || tools.ytdlp == nil ? (tools.ytdlp == nil ? "Install" : "Update") : "Install Nokren Copy") {
                        model.installYTDLP()
                    }
                    .disabled(model.toolInstall == .installing)
                }
            } footer: {
                Text("Nokren downloads the official yt-dlp_macos build from GitHub and verifies it against the published SHA-256 before replacing anything.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("ffmpeg", value: tools.ffmpeg?.path ?? "Not found")
                LabeledContent("JavaScript runtime", value: tools.jsRuntime.map { "\($0.name) — \($0.url.path)" } ?? "Not found")
            } footer: {
                Text("ffmpeg merges separate video and audio streams (brew install ffmpeg). A JavaScript runtime such as Deno or Node is needed for full YouTube support.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task(id: tools.ytdlp) {
            model.refreshToolchain()
            ytdlpVersion = nil
            if let ytdlp = model.toolchain.ytdlp {
                ytdlpVersion = (try? await YTDLPInstaller.installedVersion(of: ytdlp)) ?? "Unknown version"
            }
        }
    }

    private func isManaged(_ url: URL?) -> Bool {
        url?.deletingLastPathComponent().standardizedFileURL == Toolchain.managedDirectory.standardizedFileURL
    }
}
