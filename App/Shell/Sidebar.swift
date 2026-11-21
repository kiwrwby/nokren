import SwiftUI

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Binding var filter: TransferFilter?

    var body: some View {
        let transfers = model.transfers
        List(selection: $filter) {
            Section("Transfers") {
                ForEach(TransferFilter.statusFilters) { item in
                    SidebarRow(filter: item, count: transfers.count(where: item.includes))
                }
            }
            Section("Type") {
                ForEach(TransferFilter.kindFilters) { item in
                    SidebarRow(filter: item, count: transfers.count(where: item.includes))
                }
            }
        }
        .listStyle(.sidebar)
    }
}

struct SidebarRow: View {
    let filter: TransferFilter
    let count: Int

    var body: some View {
        Label(filter.title, systemImage: filter.systemImage)
            .badge(count)
            .tag(filter)
    }
}
