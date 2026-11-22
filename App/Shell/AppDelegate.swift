import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private(set) lazy var browserBridge = BrowserBridge(model: model)

    /// Started by the browser helper to serve a request: no window, the menu bar extra is enough.
    static let launchedInBackground = ProcessInfo.processInfo.arguments.contains("--background")

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Finder Quick Actions (Services) are delivered to the running app; pbs registers the
        // NSServices entries from Info.plist.
        NSApp.servicesProvider = ServiceProvider(model: model)
        browserBridge.apply(enabled: model.settings.settings.browserExtension)
    }

    func applicationWillTerminate(_ notification: Notification) {
        browserBridge.stop()
    }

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
