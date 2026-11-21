import SwiftUI

struct TransferTable: View {
    @Environment(AppModel.self) private var model
    let filter: TransferFilter
    let search: String
    @Binding var selection: Set<Transfer.ID>
    @State private var sortOrder = [KeyPathComparator(\Transfer.date, order: .reverse)]
    @SceneStorage("transferColumns") private var columns = TableColumnCustomization<Transfer>()
    /// Width the table actually received (after the sidebar and inspector took theirs). Drives column tiers.
    @State private var availableWidth: CGFloat = 800

    /// How many columns fit: the table sheds low-priority columns instead of pushing them off-screen.
    private var tier: ColumnTier {
        if availableWidth >= 640 { return .full }
        if availableWidth >= 500 { return .medium }
        return .compact
    }

    enum ColumnTier: Comparable {
        case compact, medium, full
    }

    var body: some View {
        let rows = model.transfers.filter(matches).sorted(using: sortOrder)
        Table(rows, selection: $selection, sortOrder: $sortOrder, columnCustomization: $columns) {
            TableColumn("Name", value: \.title) { NameCell(transfer: $0) }
                .width(min: 180, ideal: 280)
                .customizationID("name")
                .disabledCustomizationBehavior(.visibility)
            if tier >= .medium {
                TableColumn("Size", value: \.sortSize) { transfer in
                    Text(transfer.sizeBytes.map(Formatting.bytes) ?? "—")
                        .foregroundStyle(.secondary)
                }
                .width(min: 56, ideal: 76)
                .alignment(.trailing)
                .customizationID("size")
            }
            TableColumn("Progress", value: \.sortProgress) { ProgressCell(transfer: $0) }
                .width(min: 90, ideal: 140)
                .customizationID("progress")
            TableColumn("Status") { StatusCell(transfer: $0) }
                .width(min: 90, ideal: 120)
                .customizationID("status")
            if tier >= .medium {
                TableColumn("Speed") { transfer in
                    Text(transfer.speed.map { "\(Formatting.bytes(Int64($0)))/s" } ?? "")
                        .foregroundStyle(.secondary)
                }
                .width(min: 56, ideal: 80)
                .alignment(.trailing)
                .customizationID("speed")
            }
            if tier == .full {
                TableColumn("ETA") { transfer in
                    Text(transfer.secondsRemaining.map(Formatting.duration) ?? "")
                        .foregroundStyle(.secondary)
                }
                .width(min: 40, ideal: 52)
                .alignment(.trailing)
                .customizationID("eta")
                TableColumn("Saved") { SavingsText(change: $0.change) }
                    .width(min: 44, ideal: 56)
                    .alignment(.trailing)
                    .customizationID("saved")
                TableColumn("Added", value: \.date) { transfer in
                    Text(transfer.date, format: .dateTime.day().month(.abbreviated).hour().minute())
                        .foregroundStyle(.secondary)
                }
                .width(min: 80, ideal: 116)
                .customizationID("added")
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
        .monospacedDigit()
        .contextMenu(forSelectionType: Transfer.ID.self) { ids in
            TransferMenu(ids: ids)
        } primaryAction: { ids in
            model.openOutputs(ids)
        }
        .overlay {
            if rows.isEmpty {
                EmptyTransfers(filter: filter, isSearching: !search.isEmpty)
            }
        }
    }

    private func matches(_ transfer: Transfer) -> Bool {
        guard filter.includes(transfer) else { return false }
        return search.isEmpty
            || transfer.title.localizedCaseInsensitiveContains(search)
            || transfer.source.localizedCaseInsensitiveContains(search)
    }
}
