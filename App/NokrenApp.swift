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
                .frame(minWidth: 600, minHeight: 440)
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

    /// One instance, shared with the window: same AppModel, same queue, no second engine.
    /// `isInserted` lets Settings toggle it live; SceneBuilder can't conditionally include scenes.
    private var menuBarExtra: some Scene {
        MenuBarExtra("Nokren", systemImage: model.activeJobCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle", isInserted: $showsMenuBarExtra) {
            MenuBarPanel()
                .environment(model)
        }
        .menuBarExtraStyle(.window)
    }
}
