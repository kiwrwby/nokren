import SwiftUI

struct ToolMissingNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        LabeledContent {
            if model.toolInstall == .installing {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Installing yt-dlp")
            } else {
                Button("Install", action: model.installYTDLP)
            }
        } label: {
            Label {
                Text("yt-dlp Isn't Installed")
                if case .failed(let message) = model.toolInstall {
                    Text(message).foregroundStyle(Theme.failure)
                } else {
                    Text("Nokren fetches the official build from GitHub (≈37 MB) and checks its SHA-256 first.")
                }
            } icon: {
                Image(systemName: "shippingbox")
            }
        }
    }
}
