import AppKit
import SwiftUI

@main
struct NokrenApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var model: AppModel { delegate.model }

    var body: some Scene {
        Window("Nokren", id: "main") {
            MainView()
                .environment(model)
                .frame(minWidth: 600, minHeight: 440)
                .onChange(of: model.activeJobCount) { _, count in
                    NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
                }
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1080, height: 680)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Add Link…", action: model.addLink)
                    .keyboardShortcut("l")
                Button("Open Images…", action: model.chooseInputs)
                    .keyboardShortcut("o")
            }
            CommandGroup(after: .pasteboard) {
                Button("Clear Finished", action: model.queue.removeFinished)
                    .keyboardShortcut("k")
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}
