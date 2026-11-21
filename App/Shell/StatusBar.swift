import SwiftUI

/// Floating glass bar under the table: throughput, counts and tool readiness.
struct StatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let transfers = model.transfers
        let speed = model.totalSpeed
        HStack(spacing: Theme.Space.large) {
            Label("\(Formatting.bytes(Int64(speed)))/s", systemImage: "arrow.down")
                .contentTransition(.numericText(value: speed))
                .opacity(speed > 0 ? 1 : 0.45)
            Text("\(model.activeJobCount) active")
            Text("\(transfers.count { $0.status == .done }) completed")
            Divider().frame(height: 14)
            SettingsLink {
                HStack(spacing: Theme.Space.medium) {
                    ToolBadge(name: "yt-dlp", isReady: model.toolchain.ytdlp != nil)
                    ToolBadge(name: "ffmpeg", isReady: model.toolchain.ffmpeg != nil)
                    ToolBadge(name: model.toolchain.jsRuntime?.name ?? "JS", isReady: model.toolchain.jsRuntime != nil)
                }
            }
            .buttonStyle(.plain)
            .help("Tools — open Settings")
        }
        .font(.callout)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.horizontal, Theme.Space.large)
        .padding(.vertical, Theme.Space.small)
        .glassEffect(in: .capsule)
        .padding(.bottom, Theme.Space.medium)
        .animation(.smooth(duration: 0.25), value: speed)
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
        .accessibilityLabel("\(name), \(isReady ? "ready" : "missing")")
    }
}
