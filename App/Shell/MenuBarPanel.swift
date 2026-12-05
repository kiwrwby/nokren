import AppKit
import NokrenCore
import SwiftUI

struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var quickLink = ""

    var body: some View {
        VStack(spacing: 0) {
            quickAdd
            Divider()
            if idle {
                // Outside the ScrollView and at its full height: the panel window takes its minimum height, which
                // cut off a wrapped second line.
                emptyState
                    .padding(Theme.Space.medium)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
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
            }
            Divider()
            footer
        }
        .frame(width: 320)
        // Idle, the empty state sets the height; with transfers the list scrolls from 180 pt.
        .frame(minHeight: idle ? nil : 180, maxHeight: 440)
    }

    private var idle: Bool { active.isEmpty && recent.isEmpty }

    // MARK: Quick add

    private var quickAdd: some View {
        VStack(spacing: Theme.Space.small) {
            // The field has the panel's whole width: beside the buttons it had about 200 pt, and the prompt runs to
            // 240 pt in Ukrainian and Belarusian.
            TextField("Paste a link to download", text: $quickLink)
                .onSubmit(addQuickLink)
            HStack(spacing: Theme.Space.small) {
                Spacer()
                cleanButton
                quickActions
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

    @ViewBuilder
    private var quickActions: some View {
        Button("Add", systemImage: "plus", action: addQuickLink)
            .labelStyle(.iconOnly)
            .disabled(quickLink.isEmpty)
            .help("Download with the saved settings")
        Divider().frame(height: 16)
        Button("Convert Images…", systemImage: "photo.badge.plus") {
            model.startQuickConversions(Panels.chooseInputs())
        }
        .labelStyle(.iconOnly)
        .help("Pick images to convert with the saved preset")
    }

    private func addQuickLink() {
        guard !model.startQuickDownloads(quickLink).isEmpty else { return }
        quickLink = ""
    }

    // MARK: Sections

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
        Array(model.transfers.filter { $0.status == .done || $0.status == .failed }.prefix(5))
    }

    private var emptyState: some View {
        VStack(spacing: Theme.Space.small) {
            Image(systemName: "tray")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text("Nothing running")
                .font(.headline)
            Text("Add a link or convert images from here, anytime.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Space.wide)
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
        HStack(spacing: Theme.Space.medium) {
            Image(systemName: transfer.status == .failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(transfer.status == .failed ? Theme.failure : Color.green)
                .symbolRenderingMode(.hierarchical)
                .help(transfer.failure?.message ?? transfer.title)
                .accessibilityLabel(transfer.status == .failed ? "Failed" : "Done")
            Text(transfer.title)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: Theme.Space.small)
            if transfer.status == .failed {
                Button("Retry", systemImage: "arrow.clockwise") { model.retry([transfer.id]) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Retry")
            }
            if !transfer.outputs.isEmpty {
                Button("Show in Finder", systemImage: "folder") { model.revealOutputs([transfer.id]) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Show in Finder")
            }
        }
        .contextMenu {
            if transfer.status == .done { ResultMenu(model: model, files: model.resultFiles([transfer.id])) }
        }
    }

    private var footer: some View {
        HStack {
            if model.activeJobCount > 0 {
                Label("\(Formatting.bytes(Int64(model.totalSpeed)))/s", systemImage: "arrow.down")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open Nokren", systemImage: "macwindow") {
                model.openMainWindow?()
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        .font(.callout)
        .padding(.horizontal, Theme.Space.medium)
        .padding(.vertical, Theme.Space.small)
    }
}
