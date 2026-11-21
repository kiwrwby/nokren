import NokrenCore
import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filter: TransferFilter? = .all
    @State private var selection = Set<Transfer.ID>()
    @State private var search = ""
    @State private var showsInspector = false
    @State private var isDropTargeted = false
    @State private var drops = 0

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar(filter: $filter)
                .navigationSplitViewColumnWidth(min: 170, ideal: 196, max: 260)
        } detail: {
            TransferTable(filter: filter ?? .all, search: search, selection: $selection)
                // safeAreaInset, not safeAreaBar: the scroll edge effect renders in broken bands over NSTableView.
                .safeAreaInset(edge: .bottom) { StatusBar() }
                .inspector(isPresented: $showsInspector) {
                    TransferInspector(selection: selection)
                        .inspectorColumnWidth(min: 260, ideal: 300, max: 400)
                }
        }
        .navigationTitle("Nokren")
        .navigationSubtitle(subtitle)
        .searchable(text: $search, placement: .toolbar, prompt: "Filter")
        .toolbar { MainToolbar(model: model, selection: selection, showsInspector: $showsInspector) }
        .sheet(item: $model.intake) { IntakeSheet(intake: $0) }
        .overlay {
            if isDropTargeted {
                DropOverlay()
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(Theme.motion(reduceMotion), value: isDropTargeted)
        .dropDestination(for: URL.self, action: accept) { isDropTargeted = $0 }
        .sensoryFeedback(.alignment, trigger: drops)
        .onPasteCommand(of: [.fileURL, .url, .plainText]) { _ in model.pasteFromClipboard() }
        .onDeleteCommand { model.remove(selection) }
    }

    private var subtitle: String {
        let active = model.activeJobCount
        return active == 0 ? "Idle" : "\(active) active"
    }

    private func accept(_ urls: [URL], at location: CGPoint) -> Bool {
        model.receive(urls)
        drops += 1
        return true
    }
}
