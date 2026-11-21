import SwiftUI

/// Footer showing whether the external tools are in place. Opens Settings, where they can be installed.
struct ToolStatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let tools = model.toolchain
        SettingsLink {
            HStack(spacing: Theme.Space.large) {
                ToolStatus(name: "yt-dlp", detail: tools.ytdlp == nil ? "missing" : model.ytdlpVersion, isReady: tools.ytdlp != nil)
                ToolStatus(name: "ffmpeg", detail: tools.ffmpeg == nil ? "missing" : nil, isReady: tools.ffmpeg != nil)
                ToolStatus(name: tools.jsRuntime?.name ?? "js runtime", detail: tools.jsRuntime == nil ? "missing" : nil, isReady: tools.jsRuntime != nil)
                Spacer()
                Text("on-device")
                    .foregroundStyle(.tertiary)
            }
            .font(Theme.label)
            .foregroundStyle(.secondary)
            .padding(.horizontal, Theme.Space.wide)
            .padding(.vertical, Theme.Space.small - 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
        .help("Tools — open Settings")
    }
}
