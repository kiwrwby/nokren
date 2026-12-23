import NokrenCore
import SwiftUI

struct DownloadSheet: View {
    @Environment(AppModel.self) private var model
    @State private var text: String
    /// Per download, never saved: left on, the next watch link opened from a playlist would fetch the whole playlist.
    @State private var wholePlaylist = false

    init(links: [URL]) {
        _text = State(initialValue: links.map(\.absoluteString).joined(separator: "\n"))
    }

    private var scanned: (links: [URL], skipped: [String]) { InputClassifier.scan(text) }
    private var links: [URL] { scanned.links }

    var body: some View {
        @Bindable var store = model.settings
        let options = store.settings.download
        let ready = model.toolchain.ytdlp != nil

        VStack(spacing: 0) {
            SheetHeader(title: String(localized: "Add Downloads"), subtitle: subtitle) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 34))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            Form {
                Section("Links") {
                    TextField("Links", text: $text, prompt: Text("Paste one or more links"), axis: .vertical)
                        .lineLimit(2...6)
                        .labelsHidden()
                    let skipped = scanned.skipped
                    if !skipped.isEmpty {
                        Label(Formatting.notLinks(skipped), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Format") {
                    Picker("Download", selection: $store.settings.download.mode) {
                        Text("Video").tag(DownloadOptions.Mode.video)
                        Text("Audio Only").tag(DownloadOptions.Mode.audio)
                    }
                    .segmentedIfFits()
                    if options.mode == .video {
                        Picker("Quality", selection: $store.settings.download.maxHeight) {
                            Text("Best Available").tag(Int?.none)
                            ForEach([2160, 1440, 1080, 720, 480], id: \.self) { Text("Up to \($0)p").tag(Int?.some($0)) }
                        }
                    } else {
                        Picker("Audio Format", selection: $store.settings.download.audioFormat) {
                            Text("Original (No Re-encoding)").tag(DownloadOptions.AudioFormat.original)
                            Divider()
                            Text("M4A (AAC)").tag(DownloadOptions.AudioFormat.m4a)
                            Text("MP3").tag(DownloadOptions.AudioFormat.mp3)
                            Text("Opus").tag(DownloadOptions.AudioFormat.opus)
                            Text("FLAC").tag(DownloadOptions.AudioFormat.flac)
                        }
                    }
                    // Disabled, not removed, for audio: the sheet keeps its height (see OptionControls).
                    Toggle("Prefer MP4 (H.264)", isOn: $store.settings.download.preferCompatible)
                        .disabled(options.mode == .audio)
                        .help("Picks H.264 and AAC streams that QuickTime plays, up to 1080p on YouTube. Nothing is re-encoded. Turn off for 4K and the best quality, usually WebM.")
                }
                Section("Options") {
                    Toggle("Subtitles", isOn: $store.settings.download.subtitles)
                    Toggle("Whole Playlist", isOn: $wholePlaylist)
                        .help("Off: a link to a video in a playlist downloads only that video. A link to the playlist itself downloads all of it.")
                    LabeledContent("Save To") {
                        FolderMenu(folder: store.settings.downloadFolder) { picked in
                            if let picked { store.settings.downloadFolder = picked }
                        }
                    }
                }
                if !ready {
                    Section { ToolMissingNotice() }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            SheetFooter(primaryTitle: links.count > 1 ? String(localized: "Download \(links.count)") : String(localized: "Download"),
                        isPrimaryEnabled: ready && !links.isEmpty,
                        onCancel: model.dismissIntake, onPrimary: start) {
                if ready { SheetPresetMenu(model: model, inputs: links) }
            }
        }
        .frame(width: 500)
    }

    private var subtitle: String {
        switch links.count {
        case 0: String(localized: "Paste a link from YouTube, Vimeo or most other video sites")
        case 1: links[0].host() ?? links[0].absoluteString
        default: String(localized: "\(links.count) links")
        }
    }

    private func start() {
        model.startDownloads(links, wholePlaylist: wholePlaylist)
    }
}
