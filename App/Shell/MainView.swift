import NokrenCore
import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @State private var filter: TransferFilter? = .all
    @State private var selection = Set<Transfer.ID>()
    @State private var search = ""
    @State private var showsInspector = false
    @State private var isDropTargeted = false
    @State private var drops = 0
    // Layout metrics for the responsive rules. The narrow/wide decision is reconstructed from the
    // split view geometry rather than measured through the inspector, so opening and closing the
    // inspector can't flip the decision back and forth.
    @State private var windowWidth: CGFloat = 1080
    @State private var sidebarWidth: CGFloat = 196
    @State private var splitVisibility: NavigationSplitViewVisibility = .automatic

    private var detailWidth: CGFloat {
        windowWidth - (splitVisibility == .detailOnly ? 0 : sidebarWidth)
    }

    /// Below this width the inspector stops being a side column and becomes a sheet, so it never starves the table.
    private var isNarrow: Bool { detailWidth < 720 }

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: $splitVisibility) {
            Sidebar(filter: $filter)
                .navigationSplitViewColumnWidth(min: 170, ideal: 196, max: 260)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sidebarWidth = $0 }
        } detail: {
            TransferTable(filter: filter ?? .all, search: search, selection: $selection)
                // safeAreaInset, not safeAreaBar: the scroll edge effect renders in broken bands over NSTableView.
                .safeAreaInset(edge: .bottom) { StatusBar() }
                .inspector(isPresented: wideInspector) {
                    TransferInspector(selection: selection)
                        .inspectorColumnWidth(min: 260, ideal: 300, max: 400)
                }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .navigationTitle("Nokren")
        .navigationSubtitle(subtitle)
        .searchable(text: $search, placement: .toolbar, prompt: "Filter")
        .toolbar { MainToolbar(model: model, selection: selection, showsInspector: $showsInspector, isNarrow: isNarrow) }
        .sheet(isPresented: narrowInspector) {
            TransferInspector(selection: selection)
                .frame(minWidth: 460, idealWidth: 520, minHeight: 380, idealHeight: 480)
        }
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
        .onAppear { model.openMainWindow = { openWindow(id: "main") } }
    }

    /// The inspector is a trailing column while there is room for it and a sheet when there isn't.
    private var wideInspector: Binding<Bool> {
        Binding(get: { !isNarrow && showsInspector }, set: { showsInspector = $0 })
    }

    private var narrowInspector: Binding<Bool> {
        Binding(get: { isNarrow && showsInspector }, set: { showsInspector = $0 })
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
