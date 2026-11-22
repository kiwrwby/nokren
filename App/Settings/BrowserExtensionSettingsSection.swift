import NokrenBridge
import SwiftUI

/// The browser extension switch. On, Nokren serves the extension and keeps its native host
/// registered with Firefox and the Chromium browsers present (repairing it at every launch). Off,
/// it stops and removes this copy's registration.
struct BrowserExtensionSettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var rows: [Row] = []

    struct Row: Identifiable {
        var id: String { browser }
        var browser: String
        var registration: BridgeManifests.Registration
    }

    var body: some View {
        @Bindable var store = model.settings
        Section {
            Toggle("Allow the Nokren Browser Extension", isOn: $store.settings.browserExtension)
            if store.settings.browserExtension {
                ForEach(rows) { row in
                    LabeledContent(row.browser, value: Self.describe(row.registration))
                }
                if rows.contains(where: { if case .other = $0.registration { true } else { false } }) {
                    HStack {
                        Spacer()
                        Button("Use This Copy") {
                            try? BridgeManifests.install(host: BrowserBridge.helperURL)
                            refresh()
                        }
                    }
                }
            }
            if let message = model.browserBridgeError {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Browser Extension")
        } footer: {
            Text("Lets the Nokren extension in Firefox and Chromium browsers hand links, articles and PDFs to this app. Only Nokren's own extension and helper can connect, nothing listens on the network, and downloads it starts run confined to public websites.")
        }
        .task { refresh() }
        .onChange(of: store.settings.browserExtension) { _, enabled in
            (NSApp.delegate as? AppDelegate)?.browserBridge.apply(enabled: enabled)
            refresh()
        }
    }

    static func describe(_ registration: BridgeManifests.Registration) -> String {
        switch registration {
        case .this: "Ready"
        case .missing: "Not registered"
        case .broken: "Needs repair"
        case .other(let host): "Uses another copy (\(Self.appName(of: host)))"
        }
    }

    /// Profile folder → product name: "Google/Chrome Beta" → "Chrome Beta".
    static func displayName(_ folder: String) -> String {
        switch folder {
        case "BraveSoftware/Brave-Browser": "Brave"
        case "Arc/User Data": "Arc"
        default: folder.hasPrefix("Google/") ? String(folder.dropFirst("Google/".count)) : folder
        }
    }

    /// `/Applications/Nokren.app/Contents/Helpers/…` → `/Applications/Nokren.app`.
    static func appName(of host: URL) -> String {
        host.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
    }

    private func refresh() {
        rows = BridgeManifests.locations().map { location in
            Row(browser: Self.displayName(location.browser),
                registration: BridgeManifests.registration(at: location, host: BrowserBridge.helperURL))
        }
    }
}
