import NokrenBridge
import SwiftUI

/// Registers Nokren's native messaging host with the browsers. The extension itself is installed in
/// the browser; this only tells the browser where the helper is and which extension may use it.
struct BrowserExtensionSettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var installed: [String] = []
    @State private var error: String?

    var body: some View {
        Section {
            LabeledContent("Browsers", value: installed.isEmpty ? "Not set up" : installed.joined(separator: ", "))
            HStack {
                Spacer()
                if !installed.isEmpty {
                    Button("Remove") {
                        BridgeManifests.uninstall()
                        refresh()
                    }
                }
                Button(installed.isEmpty ? "Set Up" : "Update") { install() }
                    .disabled(model.browserBridgeError != nil)
            }
            if let message = error ?? model.browserBridgeError {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Browser Extension")
        } footer: {
            Text("Lets the Nokren extension in Firefox and Chromium browsers hand links, articles and PDFs to this app. Only Nokren's own extension and helper can connect; nothing listens on the network.")
        }
        .task { refresh() }
    }

    private func install() {
        do {
            try BridgeManifests.install(host: BrowserBridge.helperURL)
            error = nil
        } catch {
            self.error = "Couldn't write the browser registration: \(error.localizedDescription)"
        }
        refresh()
    }

    private func refresh() {
        let helper = BrowserBridge.helperURL.standardizedFileURL
        installed = BridgeManifests.locations()
            .filter { BridgeManifests.installedHost(at: $0)?.standardizedFileURL == helper }
            .map { $0.browser.split(separator: "/").first.map(String.init) ?? $0.browser }
    }
}
