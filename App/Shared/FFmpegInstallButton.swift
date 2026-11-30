import NokrenCore
import SwiftUI

/// Shown where ffmpeg is missing. Only offered when Homebrew is there: installing Homebrew itself needs an
/// administrator password in Terminal.
struct FFmpegInstallButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if Toolchain.homebrew != nil {
            HStack(spacing: Theme.Space.medium) {
                if model.ffmpegInstall == .installing {
                    ProgressView()
                        .controlSize(.small)
                    Text(model.ffmpegInstallStep ?? String(localized: "Installing ffmpeg…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    if case .failed(let message) = model.ffmpegInstall {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(Theme.failure)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    Button("Install with Homebrew", action: model.installFFmpeg)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}
