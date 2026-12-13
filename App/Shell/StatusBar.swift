import SwiftUI

struct StatusBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settingsTab") private var settingsTab = "general"

    var body: some View {
        let transfers = model.transfers
        let speed = model.totalSpeed
        ViewThatFits(in: .horizontal) {
            bar(speed: speed, completed: transfers.count { $0.status == .done }, tools: true)
            bar(speed: speed, completed: nil, tools: true)
            bar(speed: speed, completed: nil, tools: false)
        }
        .font(.callout)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.horizontal, Theme.Space.large)
        .padding(.vertical, Theme.Space.small)
        .glassEffect(in: .capsule)
        .padding(.bottom, Theme.Space.medium)
        .animation(Theme.motion(reduceMotion), value: speed)
    }

    private func bar(speed: Double, completed: Int?, tools: Bool) -> some View {
        HStack(spacing: Theme.Space.large) {
            // Hidden, not removed, while nothing transfers: the bar keeps its width instead of jumping.
            Label("\(Formatting.bytes(Int64(speed)))/s", systemImage: "arrow.down")
                .opacity(speed > 0 ? 1 : 0)
                .accessibilityHidden(speed <= 0)
            Text("\(model.activeJobCount) active")
            if let completed {
                Text("\(completed) completed")
            }
            Divider().frame(height: 14)
            Button {
                settingsTab = "tools"
                openSettings()
            } label: {
                if tools {
                    HStack(spacing: Theme.Space.medium) {
                        ToolBadge(name: "yt-dlp", isReady: model.toolchain.ytdlp != nil)
                        ToolBadge(name: "ffmpeg", isReady: model.toolchain.ffmpeg != nil)
                        ToolBadge(name: model.toolchain.jsRuntime?.name ?? "JS", isReady: model.toolchain.jsRuntime != nil)
                    }
                } else {
                    Image(systemName: "wrench.and.screwdriver")
                        .accessibilityLabel("Tools Settings")
                }
            }
            .buttonStyle(.plain)
            .help("Tools — open Settings")
        }
        // ViewThatFits picks by ideal width; in Thai the chosen bar then got a few points less and wrapped "yt-dlp".
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct ToolBadge: View {
    let name: String
    let isReady: Bool

    var body: some View {
        Label {
            Text(name)
        } icon: {
            Image(systemName: isReady ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(isReady ? Color.green : Color.orange)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isReady ? Text("\(name), ready") : Text("\(name), missing"))
    }
}
