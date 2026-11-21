import SwiftUI

/// Context menu for one or more selected rows.
struct TransferMenu: View {
    @Environment(AppModel.self) private var model
    let ids: Set<Transfer.ID>

    var body: some View {
        let selected = model.transfers(ids)
        if selected.contains(where: { !$0.outputs.isEmpty }) {
            Button("Open", systemImage: "arrow.up.forward.app") { model.openOutputs(ids) }
            Button("Show in Finder", systemImage: "folder") { model.revealOutputs(ids) }
            Button("Copy Path", systemImage: "doc.on.doc") { model.copy(selected.flatMap(\.outputs).map(\.path).joined(separator: "\n")) }
        }
        if selected.contains(where: \.isDownload) {
            Button("Copy Link", systemImage: "link") { model.copy(selected.filter(\.isDownload).map(\.source).joined(separator: "\n")) }
        }
        Divider()
        if selected.contains(where: { $0.status == .active || $0.status == .waiting }) {
            Button("Stop", systemImage: "stop.fill") { model.cancel(ids) }
        }
        if selected.contains(where: { $0.status == .failed || $0.status == .cancelled }) {
            Button("Retry", systemImage: "arrow.clockwise") { model.retry(ids) }
        }
        Button("Remove from List", systemImage: "minus.circle") { model.remove(ids) }
    }
}
