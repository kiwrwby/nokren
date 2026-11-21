import SwiftUI

struct EmptyTransfers: View {
    @Environment(AppModel.self) private var model
    let filter: TransferFilter
    let isSearching: Bool

    var body: some View {
        if isSearching {
            ContentUnavailableView.search
        } else if filter == .all {
            ContentUnavailableView {
                Label("No Transfers", systemImage: "tray")
            } description: {
                Text("Paste a video link or drop images anywhere in this window. Everything runs on this Mac.")
            } actions: {
                Button("Add Link", systemImage: "link.badge.plus", action: model.addLink)
                    .buttonStyle(.glassProminent)
                Button("Open Images", systemImage: "photo.badge.plus", action: model.chooseInputs)
                    .buttonStyle(.glass)
            }
        } else {
            ContentUnavailableView("Nothing \(filter.title)", systemImage: filter.systemImage)
        }
    }
}
