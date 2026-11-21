import SwiftUI

struct ToolMissingNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.medium) {
            Image(systemName: "shippingbox")
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Space.hair) {
                Text("yt-dlp isn't installed yet")
                    .font(.callout.weight(.medium))
                if case .failed(let message) = model.toolInstall {
                    Text(message).font(.caption).foregroundStyle(Theme.failure)
                } else {
                    Text("Nokren fetches the official build from GitHub (≈37 MB) and checks its SHA-256 first.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: Theme.Space.small)
            if model.toolInstall == .installing {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Installing yt-dlp")
            } else {
                Button("Install", action: model.installYTDLP)
                    .buttonStyle(.pill)
            }
        }
        .padding(Theme.Space.medium)
        .background(Theme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: Theme.Radius.control))
    }
}
