import AppKit
import NokrenCore
import SwiftUI

/// The menu bar window: what's running and how fast, quick add, recent results. Shares AppModel with the app.
struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @State private var quickLink = ""

    var body: some View {
        VStack(spacing: 0) {
            quickAdd
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.large) {
                    if !active.isEmpty {
                        section("Active", rows: active.map(activeRow))
                    }
                    if !recent.isEmpty {
                        section("Recent", rows: recent.map(recentRow))
                    }
                    if active.isEmpty && recent.isEmpty {
                        emptyState
                    }
                }
                .padding(Theme.Space.medium)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer
        }
        .frame(width: 320)
        .frame(minHeight: 180, maxHeight: 440)
    }

    // MARK: Quick add

    private var quickAdd: some View {
        HStack(spacing: Theme.Space.small) {
            TextField("Paste a link to download", text: $quickLink)
                .onSubmit(addQuickLink)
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
        .padding(Theme.Space.medium)
    }

    private func addQuickLink() {
        guard model.startQuickDownloads(quickLink) else { return }
        quickLink = ""
    }

    // MARK: Sections

    private func section(_ title: String, rows: [some View]) -> some View {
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
                    Text(transfer.status == .active ? (transfer.progress?.phase ?? "Starting") : "Waiting")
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
    }

    private var footer: some View {
        HStack {
            if model.activeJobCount > 0 {
                Label("\(Formatting.bytes(Int64(model.totalSpeed)))/s", systemImage: "arrow.down")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText(value: model.totalSpeed))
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
