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
        .safeAreaInset(edge: .bottom) {
            if model.showsSupportReminder {
                SupportReminderCard()
                    .padding(Theme.Space.small)
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.25), value: model.showsSupportReminder)
    }
}

/// The optional, occasional support note: inline at the foot of the sidebar, gone after any choice.
struct SupportReminderCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            Text("Support Nokren")
                .font(.callout.weight(.semibold))
            Text("Nokren is free, with every feature and no ads. If it saves you time, you can support its development.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Support Development") { model.supportDevelopment() }
                .controlSize(.small)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Space.medium) { secondaryButtons }
                VStack(alignment: .leading, spacing: Theme.Space.tight) { secondaryButtons }
            }
            .buttonStyle(.link)
            .font(.caption)
        }
        .padding(Theme.Space.medium)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.fill.quaternary, in: .rect(cornerRadius: Theme.Space.medium))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Support Nokren")
        .onAppear { model.supportReminderAppeared() }
    }

    @ViewBuilder private var secondaryButtons: some View {
        Button("Not Now") { model.dismissSupportReminder(permanently: false) }
        Button("Never Show Again") { model.dismissSupportReminder(permanently: true) }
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
