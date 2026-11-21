import NokrenCore
import SwiftUI

struct DownloadCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let links: [URL]

    var body: some View {
        @Bindable var store = model.settings
        let options = store.settings.download

        IntakeCard {
            Image(systemName: "arrow.down")
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: Theme.Size.glyph, height: Theme.Size.glyph)
                .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
                .accessibilityHidden(true)
            CardTitle(title: title, subtitle: subtitle)
            Spacer(minLength: 0)
        } content: {
            HStack(spacing: Theme.Space.small) {
                Picker("Get", selection: $store.settings.download.mode) {
                    Text("Video").tag(DownloadOptions.Mode.video)
                    Text("Audio").tag(DownloadOptions.Mode.audio)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .tint(Theme.control)

                if options.mode == .video {
                    QualityMenu(maxHeight: $store.settings.download.maxHeight)
                } else {
                    AudioFormatMenu(format: $store.settings.download.audioFormat)
                }
                Spacer(minLength: 0)
            }
            .animation(Theme.quick(reduceMotion), value: options.mode)

            HStack(spacing: Theme.Space.small - 2) {
                if options.mode == .video {
                    Toggle("MP4 · H.264", isOn: $store.settings.download.preferCompatible)
                        .help("Prefer streams that play everywhere. Nothing is re-encoded.")
                }
                Toggle("Subtitles", isOn: $store.settings.download.subtitles)
                    .help("Languages: \(options.subtitleLanguages)")
                Toggle("Playlist", isOn: $store.settings.download.allowPlaylist)
                    .help("Download every item when the link is a playlist")
                Spacer(minLength: Theme.Space.small)
                FolderPill(folder: store.settings.downloadFolder) { picked in
                    if let picked { store.settings.downloadFolder = picked }
                }
            }
            .toggleStyle(.pill)

            if model.toolchain.ytdlp == nil {
                ToolMissingNotice()
                    .transition(.opacity)
            }
        } footer: {
            Spacer()
            CardActions(primaryTitle: "Download", isPrimaryEnabled: model.toolchain.ytdlp != nil, onCancel: model.dismissIntake, onPrimary: start)
        }
    }

    private var title: String {
        links.count == 1 ? (links[0].host() ?? links[0].absoluteString) : "\(links.count) links"
    }

    private var subtitle: String {
        links.count == 1 ? links[0].absoluteString : Set(links.compactMap { $0.host() }).sorted().joined(separator: ", ")
    }

    private func start() {
        model.startDownloads(links)
    }
}
