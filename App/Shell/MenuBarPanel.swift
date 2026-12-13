import AppKit
import NokrenCore
import QuickLook
import SwiftUI

struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @State private var quickLink = ""
    /// Words the last Add couldn't read as links; cleared as soon as the field is typed in again.
    @State private var quickLinkSkipped: [String] = []
    @State private var isDropTargeted = false
    @State private var previewURL: URL?
    @State private var previewItems: [URL] = []
    let tray: MenuBarTray
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            quickAdd
            Divider()
            dropArea
                .padding(Theme.Space.medium)
            if !idle {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Space.large) {
                        if !active.isEmpty {
                            section("Active", rows: active.map(activeRow))
                        }
                        if !recent.isEmpty {
                            section("Recent", rows: recent.map(recentRow))
                        }
                    }
                    .padding(Theme.Space.medium)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 120)
            }
            Divider()
            footer
        }
        .frame(width: 320)
        .frame(maxHeight: 560)
        .fixedSize(horizontal: false, vertical: idle)
        .animation(Theme.motion(reduceMotion), value: tray.inputs)
        .quickLookPreview($previewURL, in: previewItems)
    }

    private var idle: Bool { active.isEmpty && recent.isEmpty }

    // MARK: Quick add

    private var quickAdd: some View {
        VStack(spacing: Theme.Space.small) {
            // The field has the panel's whole width: beside the buttons it had about 200 pt, and the prompt runs to
            // 240 pt in Ukrainian and Belarusian.
            TextField("Paste a link to download", text: $quickLink)
                .onSubmit(addQuickLink)
                .onChange(of: quickLink) { if !quickLink.isEmpty { quickLinkSkipped = [] } }
            if !quickLinkSkipped.isEmpty {
                Label(Formatting.notLinks(quickLinkSkipped), systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: Theme.Space.small) {
                Spacer()
                cleanButton
                let typed = InputClassifier.links(in: quickLink)
                if !typed.isEmpty, !model.presets(for: typed).isEmpty {
                    Menu("Apply Preset", systemImage: "square.stack") {
                        PresetMenuItems(model: model, inputs: typed, background: true) { quickLink = "" }
                    }
                    .labelStyle(.iconOnly)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Download, then apply a preset")
                }
                Button("Add", systemImage: "plus", action: addQuickLink)
                    .labelStyle(.iconOnly)
                    .disabled(quickLink.isEmpty)
                    .help("Download with the saved settings")
            }
            if let note = model.linkCleaning {
                LinkCleaningCard(note: note) {
                    model.linkCleaning = nil
                }
            }
        }
        .padding(Theme.Space.medium)
        .animation(Theme.motion(reduceMotion), value: model.linkCleaning)
    }

    /// With the field empty this is the system PasteButton: a user paste, so macOS doesn't ask for clipboard access.
    @ViewBuilder
    private var cleanButton: some View {
        if quickLink.isEmpty {
            PasteButton(payloadType: String.self) { strings in
                guard let text = strings.first else { return }
                Task { @MainActor in model.cleanAndCopyLink(text) }
            }
            .labelStyle(.iconOnly)
            .help("Clean & Copy Link from the clipboard")
        } else {
            Button("Clean & Copy Link", systemImage: "wand.and.sparkles") {
                let result = model.cleanAndCopyLink(quickLink)
                if result.status != .invalid { quickLink = result.cleaned }
            }
            .labelStyle(.iconOnly)
            .help("Remove tracking from this link and copy it")
        }
    }

    private func addQuickLink() {
        let skipped = InputClassifier.scan(quickLink).skipped
        let started = !model.startQuickDownloads(quickLink).isEmpty
        if started { quickLink = "" }
        quickLinkSkipped = skipped
        if !skipped.isEmpty { AccessibilityNotification.Announcement(Formatting.notLinks(skipped)).post() }
    }

    // MARK: Drop area and actions

    @ViewBuilder
    private var dropArea: some View {
        Group {
            if tray.inputs.isEmpty {
                VStack(spacing: Theme.Space.small) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.title2)
                        .foregroundStyle(isDropTargeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .accessibilityHidden(true)
                    Text("Drop Files Here")
                        .font(.headline)
                    Button("Choose Files…") { tray.add(Panels.chooseInputs()) }
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Space.large)
                .background {
                    RoundedRectangle(cornerRadius: Theme.Space.medium)
                        .strokeBorder(isDropTargeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Drop files here to convert, transcribe or apply a preset")
            } else {
                actions
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            tray.add(urls)
            return true
        } isTargeted: { isDropTargeted = $0 }
    }

    private var files: [URL] { tray.inputs.filter(\.isFileURL) }
    private var links: [URL] { tray.inputs.filter { !$0.isFileURL } }

    /// Operations of the existing engines that fit the dropped files, as `ResultMenu` offers for results.
    private var operations: [(ResultOperation, [URL])] {
        let candidates = files.map { ResultFile.inspect($0) }
        return ResultOperation.allCases.map { ($0, $0.inputs(from: candidates)) }.filter { !$0.1.isEmpty }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            HStack {
                Text(trayTitle)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Clear", systemImage: "xmark.circle.fill") { tray.inputs = [] }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Clear")
            }
            let operations = operations
            let presets = model.presets(for: tray.inputs)
            if operations.isEmpty, links.isEmpty, presets.isEmpty {
                Text("Nokren can't convert these files.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if !links.isEmpty {
                actionRow(String(localized: "Download"), symbol: "arrow.down.circle", start: {
                    links.forEach { model.startQuickDownloads($0.absoluteString) }
                }, options: { model.receive(links) })
            }
            ForEach(operations, id: \.0) { operation, inputs in
                actionRow(quickTitle(operation, inputs), symbol: ResultMenu.symbol(operation), start: {
                    model.startQuick(operation, inputs)
                }, options: { model.process(operation, inputs) })
            }
            if !presets.isEmpty {
                Text("Presets")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, Theme.Space.tight)
                ForEach(presets) { preset in
                    actionRow(preset.name, symbol: preset.symbol, detail: preset.summary, start: {
                        model.apply(preset, to: tray.inputs, background: true)
                    }, options: nil)
                }
            }
        }
    }

    private var trayTitle: String {
        tray.inputs.count == 1 ? tray.inputs[0].lastPathComponent : String(localized: "\(tray.inputs.count) Items")
    }

    private func quickTitle(_ operation: ResultOperation, _ inputs: [URL]) -> String {
        let saved = model.settings.settings
        switch operation {
        case .convertImage: return String(localized: "Convert to \(saved.image.format.displayName)")
        case .extractAudio:
            let format = saved.media.audioFormat.fileExtension.uppercased()
            return inputs.allSatisfy { InputClassifier.kind(of: $0) == .audio }
                ? String(localized: "Convert to \(format)") : String(localized: "Extract Audio as \(format)")
        case .convertVideo: return String(localized: "Convert to \(saved.media.container.rawValue.uppercased())")
        case .transcribe: return String(localized: "Transcribe")
        case .convertToMarkdown: return String(localized: "Convert to Markdown")
        }
    }

    /// One row: the action with the saved options, and Options… for the operation's sheet in the main window.
    private func actionRow(_ title: String, symbol: String, detail: String? = nil, start: @escaping () -> Void, options: (() -> Void)?) -> some View {
        HStack(spacing: Theme.Space.small) {
            Button {
                start()
                tray.inputs = []
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .lineLimit(1)
                        if let detail {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                } icon: {
                    Image(systemName: symbol)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.glass)
            .help(detail ?? title)
            if let options {
                Button("Options…", systemImage: "slider.horizontal.3") {
                    options()
                    tray.inputs = []
                    showMainWindow()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Options…")
            }
        }
    }

    // MARK: Transfers

    private func section(_ title: LocalizedStringKey, rows: [some View]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: Theme.Space.medium) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in row }
            }
        }
    }

    private var active: [Transfer] {
        model.transfers.filter { $0.status == .active || $0.status == .waiting }
    }

    private var recent: [Transfer] {
        Array(model.transfers.filter { $0.status == .done || $0.status == .failed || $0.status == .cancelled }.prefix(6))
    }

    private func activeRow(_ transfer: Transfer) -> some View {
        HStack(spacing: Theme.Space.medium) {
            TransferGlyph(transfer: transfer, size: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(transfer.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if transfer.status == .active, let fraction = transfer.fraction {
                    HStack(spacing: Theme.Space.small) {
                        ProgressView(value: fraction)
                            .progressViewStyle(.linear)
                            .controlSize(.small)
                        Text(Formatting.percent(fraction))
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 38, alignment: .trailing)
                    }
                    .monospacedDigit()
                } else {
                    Text(transfer.status == .active ? (transfer.progress?.phase).map(Formatting.phase) ?? String(localized: "Starting") : String(localized: "Waiting"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: Theme.Space.small)
            Button("Stop", systemImage: "stop.fill") { model.cancel([transfer.id]) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Stop")
        }
    }

    private func recentRow(_ transfer: Transfer) -> some View {
        let files = transfer.status == .done ? model.resultFiles([transfer.id]).filter(\.isUsable) : []
        return HStack(spacing: Theme.Space.medium) {
            statusSymbol(transfer)
            Text(transfer.title)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: Theme.Space.small)
            if transfer.status == .failed || transfer.status == .cancelled {
                Button("Retry", systemImage: "arrow.clockwise") { model.retry([transfer.id]) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Retry")
            }
            if !files.isEmpty {
                Button("Quick Look", systemImage: "eye") { preview(files) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Quick Look")
                Button("Show in Finder", systemImage: "folder") { model.reveal(files) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Show in Finder")
            }
        }
        // Dragged out as a copy of the file, as from the table.
        .onDrag { files.first.flatMap { NSItemProvider.result($0.url) } ?? NSItemProvider() }
        .contextMenu {
            if transfer.status == .done { ResultMenu(model: model, files: model.resultFiles([transfer.id])) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Quick Look") { preview(files) }
    }

    private func statusSymbol(_ transfer: Transfer) -> some View {
        let (symbol, style, label): (String, AnyShapeStyle, String) = switch transfer.status {
        case .failed: ("exclamationmark.triangle.fill", AnyShapeStyle(Theme.failure), String(localized: "Failed"))
        // The table's key for one stopped transfer, not the sidebar filter's "Stopped".
        case .cancelled: ("stop.circle.fill", AnyShapeStyle(.secondary), String(localized: "transfer.status.stopped", defaultValue: "Stopped"))
        default: ("checkmark.circle.fill", AnyShapeStyle(Color.green), String(localized: "Done"))
        }
        return Image(systemName: symbol)
            .foregroundStyle(style)
            .symbolRenderingMode(.hierarchical)
            .help(transfer.failure?.message ?? transfer.title)
            .accessibilityLabel(label)
    }

    /// Previewed from this panel, not the window: it works with the window closed.
    private func preview(_ files: [ResultFile]) {
        let items = files.map(AppModel.previewURL)
        guard let first = items.first else { return }
        previewItems = items
        previewURL = first
    }

    private var footer: some View {
        HStack {
            if model.activeJobCount > 0, model.totalSpeed > 0 {
                Label("\(Formatting.bytes(Int64(model.totalSpeed)))/s", systemImage: "arrow.down")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open Nokren", systemImage: "macwindow", action: showMainWindow)
        }
        .font(.callout)
        .padding(.horizontal, Theme.Space.medium)
        .padding(.vertical, Theme.Space.small)
    }

    private func showMainWindow() {
        close()
        openWindow(id: "main")
        NSApp.activate()
    }
}
