import SwiftUI

struct SettingsView: View {
    /// Shared with the status bar, which opens Settings on Tools.
    @AppStorage("settingsTab") private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag("general")
            PresetsSettings()
                .tabItem { Label("Presets", systemImage: "square.stack") }
                .tag("presets")
            TranscriptionSettings()
                .tabItem { Label("Transcription", systemImage: "captions.bubble") }
                .tag("transcription")
            ToolsSettings()
                .tabItem { Label("Tools", systemImage: "wrench.and.screwdriver") }
                .tag("tools")
        }
        .frame(width: 540)
        .scenePadding()
    }
}
