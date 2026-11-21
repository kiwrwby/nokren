import SwiftUI

/// Grouped like a torrent client: add, act on the selection, inspect. Each group shares one glass background.
struct MainToolbar: ToolbarContent {
    let model: AppModel
    let selection: Set<Transfer.ID>
    @Binding var showsInspector: Bool

    var body: some ToolbarContent {
        let selected = model.transfers(selection)
        ToolbarItemGroup(placement: .navigation) {
            Button("Add Link", systemImage: "link.badge.plus", action: model.addLink)
                .help("Add Link (⌘L)")
            Button("Open Images", systemImage: "photo.badge.plus", action: model.chooseInputs)
                .help("Open Images (⌘O)")
        }
        ToolbarItemGroup {
            Button("Stop", systemImage: "stop.fill") { model.cancel(selection) }
                .disabled(!selected.contains { $0.status == .active || $0.status == .waiting })
                .help("Stop")
            Button("Retry", systemImage: "arrow.clockwise") { model.retry(selection) }
                .disabled(!selected.contains { $0.status == .failed || $0.status == .cancelled })
                .help("Retry")
            Button("Show in Finder", systemImage: "folder") { model.revealOutputs(selection) }
                .disabled(!selected.contains { !$0.outputs.isEmpty })
                .help("Show in Finder")
            Button("Remove", systemImage: "minus.circle") { model.remove(selection) }
                .disabled(selected.isEmpty)
                .help("Remove from List (⌫). Files stay on disk.")
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            Button("Inspector", systemImage: "sidebar.trailing") { showsInspector.toggle() }
                .help(showsInspector ? "Hide Inspector" : "Show Inspector")
        }
    }
}
