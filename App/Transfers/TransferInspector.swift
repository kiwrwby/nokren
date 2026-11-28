import SwiftUI

struct TransferInspector: View {
    @Environment(AppModel.self) private var model
    let selection: Set<Transfer.ID>
    let select: (Transfer.ID) -> Void

    var body: some View {
        let selected = model.transfers(selection)
        if selected.count == 1, let transfer = selected.first {
            TransferDetail(transfer: transfer, select: select)
        } else {
            ContentUnavailableView(
                selected.isEmpty ? "No Selection" : "\(selected.count) Transfers",
                systemImage: "sidebar.trailing",
                description: Text(selected.isEmpty ? "Select a transfer to see its files, settings and log." : "Select a single transfer to see its details.")
            )
        }
    }
}
