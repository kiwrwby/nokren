import AppKit
import NokrenCore
import SwiftUI

/// Links settings: opt-in clipboard cleaning with the system's clipboard permission state, plus the
/// user's exceptions and extra parameters (shared by the menu bar, clipboard cleaning and Shortcuts).
struct LinkSettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var access = NSPasteboard.general.accessBehavior
    // Edited as typed; settings get the parsed list. Re-rendering from the list would eat a just-typed comma.
    @State private var exceptionsText = ""
    @State private var extraText = ""

    var body: some View {
        @Bindable var store = model.settings
        Section {
            Toggle("Clean links I copy", isOn: $store.settings.links.cleansClipboard)
            if store.settings.links.cleansClipboard, let accessNote {
                LabeledContent {
                    Button("Open Privacy Settings…", action: openPrivacySettings)
                } label: {
                    Text(accessNote)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            LabeledContent("Never clean") {
                TextField("Never clean", text: $exceptionsText, prompt: Text("example.com, intranet.local"))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("Also remove") {
                TextField("Also remove", text: $extraText, prompt: Text("ref, campaign_*"))
                    .font(.body.monospaced())
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
            }
        } header: {
            Text("Links")
        } footer: {
            Text("Removes known tracking parameters and unwraps redirect links on this Mac, without network requests. Signed and sign-in links are left unchanged. Clipboard cleaning replaces a copied link only when something was removed.")
        }
        .onAppear {
            exceptionsText = store.settings.links.exceptions.joined(separator: ", ")
            extraText = store.settings.links.extraParameters.joined(separator: ", ")
        }
        .onChange(of: exceptionsText) { store.settings.links.exceptions = Self.parse(exceptionsText) }
        .onChange(of: extraText) { store.settings.links.extraParameters = Self.parse(extraText) }
        .onChange(of: store.settings.links) { model.updateClipboardWatcher() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            access = NSPasteboard.general.accessBehavior
        }
    }

    private var accessNote: String? {
        switch access {
        case .alwaysAllow: nil
        case .alwaysDeny: "Clipboard access for Nokren is turned off in Privacy & Security → Paste from Other Apps."
        default: "macOS asks before Nokren reads the clipboard. After the first prompt, set Nokren to Always Allow in Privacy & Security → Paste from Other Apps; until then copied links aren't cleaned."
        }
    }

    private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    static func parse(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
