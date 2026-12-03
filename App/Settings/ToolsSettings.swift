import NokrenCore
import SwiftUI

struct ToolsSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let tools = model.toolchain
        Form {
            Section {
                ToolRow(name: "yt-dlp", path: tools.ytdlp, detail: tools.ytdlp == nil ? nil : (model.ytdlpVersion ?? "…"))
                HStack {
                    if case .failed(let message) = model.toolInstall {
                        Text(message).font(.caption).foregroundStyle(Theme.failure)
                    }
                    Spacer()
                    if model.toolInstall == .installing {
                        ProgressView().controlSize(.small).accessibilityLabel("Installing yt-dlp")
                    }
                    Button(installTitle(tools), action: model.installYTDLP)
                        .disabled(model.toolInstall == .installing)
                }
            } footer: {
                Text("Nokren downloads the official yt-dlp_macos build from GitHub and checks it against the published SHA-256 before replacing anything.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                ToolRow(name: "ffmpeg", path: tools.ffmpeg, detail: nil)
                if tools.ffmpeg == nil { FFmpegInstallButton() }
                ToolRow(name: String(localized: "JavaScript runtime"), path: tools.jsRuntime?.url, detail: tools.jsRuntime?.name)
            } footer: {
                Text("ffmpeg converts audio and video and merges downloaded streams; Nokren doesn't bundle it (brew install ffmpeg). Deno or Node unlocks every YouTube format.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            AgentSetupSection()
        }
        .formStyle(.grouped)
        .task { await model.loadToolVersion() }
    }

    private func installTitle(_ tools: Toolchain) -> String {
        guard let ytdlp = tools.ytdlp else { return String(localized: "Install") }
        let managed = ytdlp.deletingLastPathComponent().standardizedFileURL == Toolchain.managedDirectory.standardizedFileURL
        return managed ? String(localized: "Update") : String(localized: "Install Nokren Copy")
    }
}
