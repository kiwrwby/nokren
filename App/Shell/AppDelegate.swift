import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    /// Finder "Open With", drops on the Dock icon and `open -a`: all files arrive in one call.
    /// (SwiftUI's onOpenURL only delivers the first of several.)
    func application(_ application: NSApplication, open urls: [URL]) {
        model.receive(urls)
    }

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
