import SwiftUI

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage("showsMenuBarExtra") private var showsMenuBarExtra = true
    @AppStorage("notifiesOnBackground") private var notifiesOnBackground = true

    var body: some View {
        @Bindable var store = model.settings
        Form {
            Section("Save to") {
                LabeledContent("Downloads") {
                    FolderMenu(folder: store.settings.downloadFolder) { picked in
                        if let picked { store.settings.downloadFolder = picked }
                    }
                }
                outputFolder("Images", $store.settings.imageOutputFolder)
                outputFolder("Media", $store.settings.mediaOutputFolder)
                outputFolder("Transcription", $store.settings.transcriptionOutputFolder)
                outputFolder("Documents", $store.settings.documentOutputFolder)
            }
            Section {
                Toggle(isOn: $showsMenuBarExtra) {
                    Text("Show in menu bar")
                    Text("Current jobs, speed, quick add and recent results, one click away. Takes effect immediately; the Dock icon stays.")
                }
                Toggle(isOn: $notifiesOnBackground) {
                    Text("Notify about background jobs")
                    Text("Completion and failure alerts for jobs started from the menu bar or Finder. Delivered quietly unless you allow banners for Nokren in System Settings.")
                }
                .onChange(of: notifiesOnBackground) { _, on in
                    if on { Notifier.requestAuthorizationIfNeeded() }
                }
            }
            Section {
                LabeledContent("Share Menu") {
                    // System Settings › General › Login Items & Extensions, at Sharing; there is no API to turn it on.
                    Button("Open Extension Settings…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=com.apple.share-services")!)
                    }
                }
            } footer: {
                Text("Send images, audio, video, PDFs and web links to Nokren from the Share menu of any app. macOS adds new share extensions turned off: turn Nokren on in the extension settings, or in the list of extensions at the end of a Share menu.")
            }
            if let url = model.supportURL {
                Section {
                    LabeledContent {
                        SupportButton(url: url, alignment: .trailing)
                    } label: {
                        Label {
                            Text("Support Nokren")
                            Text("Nokren is free, with every feature. Support is voluntary and unlocks nothing extra.")
                        } icon: {
                            Image(systemName: "heart")
                                .foregroundStyle(.tint)
                        }
                    }
                }
            }
        }
    }

    private func outputFolder(_ title: LocalizedStringKey, _ folder: Binding<URL?>) -> some View {
        LabeledContent(title) {
            FolderMenu(folder: folder.wrappedValue, placeholder: "Next to Originals", allowsPlaceholder: true) { folder.wrappedValue = $0 }
        }
    }
}
