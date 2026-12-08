import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: AppModel
    private(set) lazy var browserBridge = BrowserBridge(model: model)
    private var statusItem: StatusItemController?

    static let launchedInBackground = ProcessInfo.processInfo.arguments.contains("--background")

    override init() {
        Self.yieldToRunningInstance()
        model = AppModel()
        super.init()
    }

    /// Two copies with one bundle identifier (another path, `open -n`) would share history, settings and the bridge
    /// socket, and the last to quit would lose the other's history and unlink its socket. The one already running
    /// stays; this one leaves before it reads or writes anything.
    private static func yieldToRunningInstance() {
        guard let id = Bundle.main.bundleIdentifier,
              let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0 != .current })
        else { return }
        if !launchedInBackground { running.activate() }
        exit(0)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Until the window has appeared once (a background or Finder launch) there is no openWindow action to call;
        // opening the app again makes SwiftUI show its window, as a click on the Dock icon does.
        if model.openMainWindow == nil {
            model.openMainWindow = {
                NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
            }
        }
        statusItem = StatusItemController(model: model)
        NSApp.servicesProvider = ServiceProvider(model: model)
        browserBridge.apply(enabled: model.settings.settings.browserExtension)
    }

    func applicationWillTerminate(_ notification: Notification) {
        browserBridge.stop()
    }

    /// SwiftUI quits an app whose only `Window` closes; Nokren keeps running for its jobs, the menu bar extra, Finder
    /// services and the browser bridge. The Dock icon or Open Nokren brings the window back.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// SwiftUI's onOpenURL only delivers the first of several files.
    func application(_ application: NSApplication, open urls: [URL]) {
        model.receive(urls)
    }

    /// Running yt-dlp/ffmpeg would outlive the app: ask, then stop them and wait for the processes to exit.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = model.activeJobCount
        guard running > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = running == 1 ? String(localized: "A job is still running") : String(localized: "\(running) jobs are still running")
        alert.informativeText = String(localized: "Quitting cancels them. Partially downloaded files are removed.")
        alert.addButton(withTitle: String(localized: "Quit"))
        alert.addButton(withTitle: String(localized: "Keep Running"))
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        Task {
            await model.queue.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
