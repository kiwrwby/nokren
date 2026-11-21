import AppKit
import NokrenCore
import SwiftUI

@main
struct NokrenApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var model: AppModel { delegate.model }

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

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    /// Running yt-dlp/ffmpeg would outlive the app; ask, then stop them and wait for the processes to exit.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = model.activeJobCount
        guard running > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = running == 1 ? "A job is still running" : "\(running) jobs are still running"
        alert.informativeText = "Quitting cancels them. Partially downloaded files are removed."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Keep Running")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        Task {
            await model.queue.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

extension Color {
    /// Signal orange: the only saturated color in the UI, reserved for primary actions and live progress.
    static let nokrenAccent = Color(red: 0.93, green: 0.45, blue: 0.20)
}
