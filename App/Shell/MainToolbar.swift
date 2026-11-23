import SwiftUI

/// Grouped like a torrent client: add, act on the selection, inspect. Each group shares one glass background.
/// At narrow widths the labels collapse to icons so the toolbar stays usable next to the search field.
struct MainToolbar: ToolbarContent {
    let model: AppModel
    let selection: Set<Transfer.ID>
    @Binding var showsInspector: Bool
    var isNarrow = false

    var body: some ToolbarContent {
        let selected = model.transfers(selection)
        ToolbarItemGroup(placement: .navigation) {
            Button("Add Link", systemImage: "link.badge.plus", action: model.addLink)
                .toolbarLabels(narrow: isNarrow)
                .help("Add Link (⌘L)")
            Button("Open Files", systemImage: "doc.badge.plus", action: model.chooseInputs)
                .toolbarLabels(narrow: isNarrow)
                .help("Open Images, Media or PDFs (⌘O)")
        }
        ToolbarItemGroup {
            Button("Stop", systemImage: "stop.fill") { model.cancel(selection) }
                .toolbarLabels(narrow: isNarrow)
                .disabled(!selected.contains { $0.status == .active || $0.status == .waiting })
                .help("Stop")
            Button("Retry", systemImage: "arrow.clockwise") { model.retry(selection) }
                .toolbarLabels(narrow: isNarrow)
                .disabled(!selected.contains { $0.status == .failed || $0.status == .cancelled })
                .help("Retry")
            Button("Show in Finder", systemImage: "folder") { model.revealOutputs(selection) }
                .toolbarLabels(narrow: isNarrow)
                .disabled(!selected.contains { !$0.outputs.isEmpty })
                .help("Show in Finder")
            Button("Remove", systemImage: "minus.circle") { model.remove(selection) }
                .toolbarLabels(narrow: isNarrow)
                .disabled(selected.isEmpty)
                .help("Remove from List (⌫). Files stay on disk.")
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            Button("Inspector", systemImage: "sidebar.trailing") { showsInspector.toggle() }
                .toolbarLabels(narrow: isNarrow)
                .help(showsInspector ? "Hide Inspector" : "Show Inspector")
        }
    }
}

private struct NarrowToolbarLabels: ViewModifier {
    let narrow: Bool

    func body(content: Content) -> some View {
        if narrow {
            content.labelStyle(.iconOnly)
        } else {
            content
        }
    }
}

extension View {
    func toolbarLabels(narrow: Bool) -> some View {
        modifier(NarrowToolbarLabels(narrow: narrow))
    }
}
