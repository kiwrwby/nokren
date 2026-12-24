import SwiftUI

struct SettingsView: View {
    /// Shared with the status bar, which opens Settings on Tools.
    @AppStorage("settingsTab") private var pane = SettingsPane.general

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: Binding($pane)) {
                Section { row(.general) }
                Section {
                    row(.downloads)
                    row(.links)
                    row(.transcription)
                    row(.documents)
                    row(.presets)
                }
                Section {
                    row(.browser)
                    row(.tools)
                }
            }
            .listStyle(.sidebar)
            .toolbar(removing: .sidebarToggle)
            // The Settings window ignores a fixed column width and falls back to 148 pt.
            .navigationSplitViewColumnWidth(min: 248, ideal: 248, max: 248)
            .frame(minWidth: 248)
        } detail: {
            detail
                .formStyle(.grouped)
                .navigationTitle(pane.title)
        }
        .frame(width: 800, height: 620)
    }

    private func row(_ pane: SettingsPane) -> some View {
        Label(pane.title, systemImage: pane.systemImage).tag(pane)
    }

    @ViewBuilder private var detail: some View {
        switch pane {
        case .general: GeneralSettings()
        case .downloads: DownloadSettings()
        case .links: LinkSettings()
        case .transcription: TranscriptionSettings()
        case .documents: DocumentSettings()
        case .presets: PresetsSettings()
        case .browser: BrowserExtensionSettings()
        case .tools: ToolsSettings()
        }
    }
}
