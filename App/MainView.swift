import AppKit
import NokrenCore
import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch model.intake {
                case nil:
                    DropZone(isTargeted: isDropTargeted)
                case .links(let links):
                    DownloadCard(links: links)
                case .images(let images):
                    ImageCard(images: images)
                case .unsupported(let files):
                    UnsupportedCard(files: files)
                }
            }
            .padding(16)
            .animation(.snappy(duration: 0.2), value: model.intake)

            Divider()
            QueueView()
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.receive(urls)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .onPasteCommand(of: [.fileURL, .url, .plainText]) { _ in model.pasteFromClipboard() }
        .toolbar {
            ToolbarItem {
                Button("Clear Finished", systemImage: "checklist.checked") { model.queue.removeFinished() }
                    .help("Clear finished jobs (⌘K)")
                    .disabled(!model.queue.jobs.contains { $0.state.isFinished })
            }
        }
    }
}

private struct DropZone: View {
    @Environment(AppModel.self) private var model
    let isTargeted: Bool
    @State private var linkText = ""
    @FocusState private var linkFocused: Bool

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: isTargeted ? "arrow.down.circle.fill" : "arrow.down.circle")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(isTargeted ? Color.nokrenAccent : .secondary)
                .contentTransition(.symbolEffect(.replace))
            VStack(spacing: 4) {
                Text("Drop images or paste a link")
                    .font(.title3.weight(.semibold))
                Text("Links are downloaded with yt-dlp. Images are converted and compressed on this Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 8) {
                TextField("https://", text: $linkText)
                    .textFieldStyle(.roundedBorder)
                    .focused($linkFocused)
                    .onSubmit(submit)
                    .accessibilityLabel("Link to download")
                Button("Add", action: submit)
                    .disabled(InputClassifier.links(in: linkText).isEmpty)
                Button("Choose Files…") { model.chooseFiles() }
            }
            .frame(maxWidth: 460)
        }
        .padding(.vertical, 26)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isTargeted ? Color.nokrenAccent.opacity(0.08) : .clear)
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isTargeted ? Color.nokrenAccent : Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
        }
        .animation(.easeOut(duration: 0.15), value: isTargeted)
    }

    private func submit() {
        model.receive(text: linkText)
        if model.intake != nil { linkText = "" }
    }
}

private struct DownloadCard: View {
    @Environment(AppModel.self) private var model
    let links: [URL]

    var body: some View {
        @Bindable var store = model.settings
        let options = store.settings.download
        let ready = model.toolchain.ytdlp != nil

        Card(title: links.count == 1 ? "Download" : "Download \(links.count) links", systemImage: "arrow.down.circle") {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(links.prefix(3), id: \.self) { link in
                    Text(link.absoluteString)
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                if links.count > 3 {
                    Text("and \(links.count - 3) more").font(.callout).foregroundStyle(.secondary)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    RowLabel("Get")
                    Picker("Get", selection: $store.settings.download.mode) {
                        Text("Video").tag(DownloadOptions.Mode.video)
                        Text("Audio only").tag(DownloadOptions.Mode.audio)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                if options.mode == .video {
                    GridRow {
                        RowLabel("Quality")
                        Picker("Quality", selection: $store.settings.download.maxHeight) {
                            Text("Best available").tag(Int?.none)
                            ForEach([2160, 1440, 1080, 720, 480], id: \.self) { Text("Up to \($0)p").tag(Int?.some($0)) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    GridRow {
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        Toggle("Prefer MP4 (H.264) for compatibility", isOn: $store.settings.download.preferCompatible)
                            .help("Picks H.264/AAC streams when the site offers them. Nothing is re-encoded.")
                    }
                } else {
                    GridRow {
                        RowLabel("Format")
                        Picker("Format", selection: $store.settings.download.audioFormat) {
                            Text("Original (no re-encoding)").tag(DownloadOptions.AudioFormat.original)
                            Divider()
                            Text("M4A (AAC)").tag(DownloadOptions.AudioFormat.m4a)
                            Text("MP3").tag(DownloadOptions.AudioFormat.mp3)
                            Text("Opus").tag(DownloadOptions.AudioFormat.opus)
                            Text("FLAC").tag(DownloadOptions.AudioFormat.flac)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    HStack(spacing: 16) {
                        Toggle("Subtitles", isOn: $store.settings.download.subtitles)
                            .help("Languages: \(options.subtitleLanguages). Change in Settings.")
                        Toggle("Whole playlist", isOn: $store.settings.download.allowPlaylist)
                    }
                }
                GridRow {
                    RowLabel("Save to")
                    FolderButton(url: store.settings.downloadFolder) { store.settings.downloadFolder = $0 }
                }
            }

            if !ready {
                ToolMissingNotice()
            }
        } actions: {
            Button("Cancel") { model.intake = nil }
                .keyboardShortcut(.cancelAction)
            Button("Download") { model.startDownloads(links) }
                .keyboardShortcut(.defaultAction)
                .disabled(!ready)
        }
    }
}

private struct ToolMissingNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 4) {
                Text("yt-dlp isn't installed.")
                Text("Nokren downloads the official build from GitHub (about 37 MB) and checks its SHA-256 before using it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if case .failed(let message) = model.toolInstall {
                    Text(message).font(.callout).foregroundStyle(.red)
                }
            }
            Spacer()
            if model.toolInstall == .installing {
                ProgressView().controlSize(.small)
            } else {
                Button("Install yt-dlp") { model.installYTDLP() }
            }
        }
        .padding(10)
        .background(.yellow.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct ImageCard: View {
    @Environment(AppModel.self) private var model
    let images: [URL]

    var body: some View {
        @Bindable var store = model.settings
        let options = store.settings.image
        let totalBytes = images.compactMap(OutputFile.size(of:)).reduce(0, +)

        Card(title: images.count == 1 ? "Convert image" : "Convert \(images.count) images", systemImage: "photo.stack") {
            HStack(spacing: 6) {
                ForEach(images.prefix(8), id: \.self) { Thumbnail(url: $0) }
                if images.count > 8 {
                    Text("+\(images.count - 8)").font(.callout.monospacedDigit()).foregroundStyle(.secondary).padding(.leading, 4)
                }
                Spacer()
                Text(Formatting.bytes(totalBytes)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    RowLabel("Preset")
                    Menu(ImagePreset.builtIn.first { $0.options == options }?.name ?? "Custom") {
                        ForEach(ImagePreset.builtIn) { preset in
                            Button(presetTitle(preset)) { store.settings.image = preset.options }
                        }
                    }
                    .fixedSize()
                }
                GridRow {
                    RowLabel("Format")
                    Picker("Format", selection: $store.settings.image.format) {
                        ForEach(ImageFormat.allCases.filter(\.isAvailable)) { Text($0.displayName).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if !options.format.isAlwaysLossless {
                    if options.format.hasLosslessOption {
                        GridRow {
                            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                            Toggle("Lossless", isOn: $store.settings.image.lossless)
                        }
                    }
                    if !(options.lossless && options.format.hasLosslessOption) {
                        GridRow {
                            RowLabel("Quality")
                            HStack {
                                Slider(value: $store.settings.image.quality, in: 0.1...1, step: 0.01)
                                    .frame(maxWidth: 220)
                                    .accessibilityValue(options.quality.formatted(.percent.precision(.fractionLength(0))))
                                Text(options.quality.formatted(.percent.precision(.fractionLength(0))))
                                    .font(.callout.monospacedDigit())
                                    .frame(width: 40, alignment: .trailing)
                            }
                        }
                    }
                }
                GridRow {
                    RowLabel("Size")
                    Picker("Size", selection: $store.settings.image.maxPixelSize) {
                        Text("Original").tag(Int?.none)
                        ForEach([4096, 2560, 2048, 1600, 1080, 640], id: \.self) { Text("Longest side \($0) px").tag(Int?.some($0)) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Toggle("Remove location and camera info", isOn: Binding(
                        get: { store.settings.image.metadata == .strip },
                        set: { store.settings.image.metadata = $0 ? .strip : .keep }
                    ))
                    .help("Color profile and orientation are always kept.")
                }
                GridRow {
                    RowLabel("Save to")
                    HStack {
                        Picker("Save to", selection: Binding(
                            get: { store.settings.imageOutputFolder == nil },
                            set: { nextToOriginals in
                                if nextToOriginals {
                                    store.settings.imageOutputFolder = nil
                                } else if let folder = chooseFolder(startingAt: images.first?.deletingLastPathComponent()) {
                                    store.settings.imageOutputFolder = folder
                                }
                            }
                        )) {
                            Text("Next to originals").tag(true)
                            Text(store.settings.imageOutputFolder?.lastPathComponent ?? "Folder…").tag(false)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            }
            Text("Originals are never modified. Existing files are never overwritten.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } actions: {
            Button("Cancel") { model.intake = nil }
                .keyboardShortcut(.cancelAction)
            Button(images.count == 1 ? "Convert" : "Convert \(images.count)") { model.startConversions(images) }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func presetTitle(_ preset: ImagePreset) -> String {
        let o = preset.options
        var parts = [o.format.displayName]
        if !o.format.isAlwaysLossless { parts.append(o.quality.formatted(.percent.precision(.fractionLength(0)))) }
        if let size = o.maxPixelSize { parts.append("\(size) px") }
        return "\(preset.name) — \(parts.joined(separator: ", "))"
    }
}

private struct UnsupportedCard: View {
    @Environment(AppModel.self) private var model
    let files: [URL]

    var body: some View {
        Card(title: "Nothing to do with these yet", systemImage: "questionmark.folder") {
            Text("Nokren currently converts images and downloads links. Video and audio conversion is next.")
                .foregroundStyle(.secondary)
            Text(files.map(\.lastPathComponent).prefix(4).joined(separator: ", "))
                .font(.callout)
                .lineLimit(2)
        } actions: {
            Button("OK") { model.intake = nil }
                .keyboardShortcut(.defaultAction)
        }
    }
}

extension AppModel {
    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.image, .folder]
        if panel.runModal() == .OK { receive(panel.urls) }
    }
}
