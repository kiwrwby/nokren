import AppKit
import NokrenCore
import SwiftUI

@main
struct NokrenApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Nokren", id: "main") {
            MainView()
                .environment(model)
                .frame(minWidth: 560, minHeight: 520)
                .onOpenURL { model.receive([$0]) }
                .onChange(of: model.activeJobCount) { _, count in
                    NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
                }
        }
        .defaultSize(width: 680, height: 720)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Open…") { model.chooseFiles() }
                    .keyboardShortcut("o")
            }
            CommandGroup(after: .pasteboard) {
                Button("Clear Finished") { model.queue.removeFinished() }
                    .keyboardShortcut("k")
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

extension Color {
    /// Signal orange: the only saturated color in the UI, reserved for primary actions and live progress.
    static let nokrenAccent = Color(red: 0.93, green: 0.45, blue: 0.20)
}
