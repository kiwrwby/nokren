import AppKit
import SwiftUI

@main
struct NokrenApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @AppStorage("showsMenuBarExtra") private var showsMenuBarExtra = true
    private var model: AppModel { delegate.model }

    var body: some Scene {
        Window("Nokren", id: "main") {
            MainView()
                .environment(model)
                .frame(minWidth: 640, minHeight: 440)
                .onChange(of: model.activeJobCount) { _, count in
                    NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
                }
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1080, height: 680)
        .defaultLaunchBehavior(AppDelegate.launchedInBackground ? .suppressed : .automatic)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Add Link…", action: model.addLink)
                    .keyboardShortcut("l")
                Button("Open Files…", action: model.chooseInputs)
                    .keyboardShortcut("o")
            }
            ResultCommands(model: model)
            CommandGroup(after: .pasteboard) {
                Button("Clear Finished", action: model.queue.removeFinished)
                    .keyboardShortcut("k")
            }
        }

        menuBarExtra

        Settings {
            SettingsView()
                .environment(model)
        }
    }

    /// `isInserted` lets Settings toggle it live; SceneBuilder can't conditionally include scenes.
    private var menuBarExtra: some Scene {
        MenuBarExtra(isInserted: $showsMenuBarExtra) {
            MenuBarPanel()
                .environment(model)
        } label: {
            // With a title and a system image, VoiceOver read the symbol's name ("Arrow Down Circle").
            Image(systemName: model.activeJobCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
                .accessibilityLabel(model.activeJobCount > 0 ? Text("Nokren, \(model.activeJobCount) active") : Text("Nokren"))
        }
        .menuBarExtraStyle(.window)
    }
}
