import AppKit
import SwiftUI

struct TransferTable: View {
    @Environment(AppModel.self) private var model
    let filter: TransferFilter
    let search: String
    @Binding var selection: Set<Transfer.ID>
    @State private var sortOrder = [KeyPathComparator(\Transfer.date, order: .reverse)]
    @SceneStorage("transferColumns") private var columns = TableColumnCustomization<Transfer>()
    @State private var availableWidth: CGFloat = 800

    /// A tier shows only when all its columns fit at their minimum width; each column also takes about 17 pt of cell
    /// padding. Fixed thresholds of 640 and 500 clipped Status, Speed or the last three columns at 700–940 pt windows.
    private var tier: ColumnTier {
        func fits(_ minimums: [CGFloat]) -> Bool { availableWidth >= minimums.reduce(10) { $0 + $1 + 17 } }
        let medium = [Width.name, Width.size, Width.progress, Width.status, Width.speed]
        if fits(medium + [Width.eta, Width.saved, Width.added]) { return .full }
        if fits(medium) { return .medium }
        return .compact
    }

    private enum Width {
        static let name: CGFloat = 180, progress: CGFloat = 90, status: CGFloat = 110
        /// The widest sizes in the user's language: Arabic spells out kilobytes ("812 كيلوبايت", 70 pt) where English
        /// needs 43 pt, and a fixed 56 pt minimum clipped it.
        static let size: CGFloat = max(56, [999, 999_000, 999_000_000].map {
            (Formatting.bytes($0) as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)]).width.rounded(.up) + 2
        }.max()!)
        static let speed: CGFloat = size + 12, eta: CGFloat = 40, saved: CGFloat = 44, added: CGFloat = 80
    }

    enum ColumnTier: Comparable {
        case compact, medium, full
    }

    var body: some View {
        let rows = model.transfers.filter(matches).sorted(using: sortOrder)
        Table(of: Transfer.self, selection: $selection, sortOrder: $sortOrder, columnCustomization: $columns) {
            TableColumn("Name", value: \.title) { NameCell(transfer: $0) }
                .width(min: Width.name, ideal: 280)
                .customizationID("name")
                .disabledCustomizationBehavior(.visibility)
            if tier >= .medium {
                // Its own key: "Size" also labels image and video dimensions, and the header has less room than they do.
                TableColumn(String(localized: "transfer.column.size", defaultValue: "Size", comment: "Transfer table header: file size"),
                            value: \.sortSize) { transfer in
                    Text(transfer.sizeBytes.map(Formatting.bytes) ?? "—")
                        .foregroundStyle(.secondary)
                }
                .width(min: Width.size, ideal: max(76, Width.size))
                .alignment(.trailing)
                .customizationID("size")
            }
            TableColumn("Progress", value: \.sortProgress) { ProgressCell(transfer: $0) }
                .width(min: Width.progress, ideal: 140)
                .customizationID("progress")
            TableColumn("Status") { StatusCell(transfer: $0) }
                .width(min: Width.status, ideal: 130)
                .customizationID("status")
            if tier >= .medium {
                TableColumn("Speed") { transfer in
                    Text(transfer.speed.map { "\(Formatting.bytes(Int64($0)))/s" } ?? "")
                        .foregroundStyle(.secondary)
                }
                .width(min: Width.speed, ideal: 80)
                .alignment(.trailing)
                .customizationID("speed")
            }
            if tier == .full {
                TableColumn("ETA") { transfer in
                    Text(transfer.secondsRemaining.map(Formatting.duration) ?? "")
                        .foregroundStyle(.secondary)
                }
                .width(min: Width.eta, ideal: 52)
                .alignment(.trailing)
                .customizationID("eta")
                TableColumn("Saved") { SavingsText(change: $0.change) }
                    .width(min: Width.saved, ideal: 56)
                    .alignment(.trailing)
                    .customizationID("saved")
                TableColumn("Added", value: \.date) { transfer in
                    // Long month names and 12-hour times don't fit the default width in every language: the time goes
                    // first, then the month turns numeric. The tooltip keeps the whole date.
                    ViewThatFits(in: .horizontal) {
                        Text(transfer.date, format: .dateTime.day().month(.abbreviated).hour().minute())
                        Text(transfer.date, format: .dateTime.day().month(.abbreviated))
                        Text(transfer.date, format: .dateTime.day().month(.twoDigits))
                    }
                    .foregroundStyle(.secondary)
                    .help(transfer.date.formatted(date: .long, time: .shortened))
                }
                .width(min: Width.added, ideal: 116)
                .customizationID("added")
            }
        } rows: {
            ForEach(rows) { transfer in
                // One file per row drag: the first usable output. Other outputs drag from the inspector.
                TableRow(transfer).itemProvider { dragItem(transfer) }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
        .background(ColumnRefit(tier: tier))
        .monospacedDigit()
        .contextMenu(forSelectionType: Transfer.ID.self) { ids in
            TransferMenu(ids: ids)
        } primaryAction: { ids in
            model.openOutputs(ids)
        }
        // Space toggles Quick Look like Finder. Only while the table has focus, so typing a space in the
        // search field or a sheet is never taken.
        .onKeyPress(.space) {
            model.toggleQuickLook(selection)
            return .handled
        }
        .onCopyCommand {
            model.resultFiles(selection).filter(\.isUsable).compactMap { NSItemProvider.result($0.url) }
        }
        .overlay {
            if rows.isEmpty {
                EmptyTransfers(filter: filter, isSearching: !search.isEmpty)
            }
        }
    }

    private func dragItem(_ transfer: Transfer) -> NSItemProvider? {
        guard transfer.status == .done else { return nil }
        let url = transfer.files.map { $0.first(where: \.isUsable)?.url } ?? transfer.outputs.first
        return url.flatMap(NSItemProvider.result)
    }

    private func matches(_ transfer: Transfer) -> Bool {
        guard filter.includes(transfer) else { return false }
        return search.isEmpty
            || transfer.title.localizedCaseInsensitiveContains(search)
            || transfer.source.localizedCaseInsensitiveContains(search)
    }
}

/// NSTableView fits its columns to a new width when the frame changes. A tier's columns arrive a pass later, after
/// the frame already changed (Zoom, a one-step resize), so they stayed clipped until the next resize; this fits
/// them once they're there.
private struct ColumnRefit: NSViewRepresentable {
    let tier: TransferTable.ColumnTier

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        guard context.coordinator.tier != tier else { return }
        context.coordinator.tier = tier
        DispatchQueue.main.async {
            var ancestor = view.superview
            while let current = ancestor, Self.table(in: current) == nil { ancestor = current.superview }
            ancestor.flatMap(Self.table)?.sizeToFit()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var tier: TransferTable.ColumnTier?
    }

    private static func table(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for child in view.subviews {
            if let table = table(in: child) { return table }
        }
        return nil
    }
}
