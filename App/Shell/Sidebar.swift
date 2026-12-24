import SwiftUI

struct Sidebar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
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
            VStack(spacing: Theme.Space.small) {
                if model.showsSupportReminder {
                    SupportReminderCard()
                        .transition(.opacity)
                }
                Button { openSettings() } label: {
                    Label { Text("Settings") } icon: { Image(systemName: "gearshape").imageScale(.large) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.accessoryBar)
                .controlSize(.large)
                .help("Settings (⌘,)")
            }
            .padding(Theme.Space.small)
        }
        .animation(Theme.motion(reduceMotion), value: model.showsSupportReminder)
    }
}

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
            if let url = model.supportURL {
                SupportButton(url: url)
                    .controlSize(.small)
            }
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
