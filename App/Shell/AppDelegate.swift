import AppKit
import NokrenCore
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: AppModel
    private(set) lazy var browserBridge = BrowserBridge(model: model)
    private var statusItem: StatusItemController?

    static let launchedInBackground = ProcessInfo.processInfo.arguments.contains("--background")

    /// Another process of this app that was running when this one started (another copy of the app, `open -n`).
    /// Two would share history, settings and the bridge socket, and the last to quit would lose the other's history
    /// and unlink its socket, so this one only hands over the files it was opened with and leaves: no window, no
    /// Dock icon, no `AppModel.start()`.
    static let runningInstance: NSRunningApplication? = Bundle.main.bundleIdentifier.flatMap { id in
        NSRunningApplication.runningApplications(withBundleIdentifier: id).first { $0 != .current }
    }
    /// Hand-overs still waiting for LaunchServices; the process leaves when the last one is through.
    private var pendingHandOvers = 0

    override init() {
        model = AppModel()
        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        if Self.runningInstance != nil { NSApp.setActivationPolicy(.prohibited) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Files a launch was opened with arrive before this; with none, there is nothing to hand over.
        if let running = Self.runningInstance {
            if pendingHandOvers == 0 {
                if !Self.launchedInBackground { running.activate() }
                exit(0)
            }
            return
        }
        model.start()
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

    /// LaunchServices delivers the files to the running process, as a double-click in Finder would. If that fails
    /// the files are listed in an alert instead of being dropped.
    private func handOver(_ urls: [URL], to running: NSRunningApplication) {
        pendingHandOvers += 1
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = !Self.launchedInBackground
        guard let target = running.bundleURL else { return failHandOver(urls, error: nil) }
        NSWorkspace.shared.open(urls, withApplicationAt: target, configuration: configuration) { app, error in
            DispatchQueue.main.async {
                if let error { return self.failHandOver(urls, error: error) }
                // Both copies can run from one path (`open -n`); LaunchServices must not have handed the files back here.
                if app?.processIdentifier == ProcessInfo.processInfo.processIdentifier { return self.failHandOver(urls, error: nil) }
                Self.log.notice("Handed \(urls.count, privacy: .public) items to process \(app?.processIdentifier ?? 0, privacy: .public)")
                self.pendingHandOvers -= 1
                if self.pendingHandOvers == 0 { exit(0) }
            }
        }
    }

    private func failHandOver(_ urls: [URL], error: Error?) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = String(localized: "Couldn't pass the files to the Nokren that is already running")
        alert.informativeText = (urls.map(\.path) + [error?.localizedDescription].compactMap { $0 }).joined(separator: "\n")
        alert.runModal()
        exit(1)
    }

    func applicationWillTerminate(_ notification: Notification) {
        browserBridge.stop()
    }

    /// SwiftUI quits an app whose only `Window` closes; Nokren keeps running for its jobs, the menu bar extra, Finder
    /// services and the browser bridge. The Dock icon or Open Nokren brings the window back.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// SwiftUI's onOpenURL only delivers the first of several files.
    func application(_ application: NSApplication, open urls: [URL]) {
        Self.log.notice("Opened with \(urls.count, privacy: .public) items")
        guard let running = Self.runningInstance else {
            let inputs = adoptShared(urls)
            model.receive(inputs)
            #if DEBUG
            // Headless QA runs (scripts/qa) read what arrived from the log; the window would take the user's screen.
            if ProcessInfo.processInfo.environment["NOKREN_QA_HEADLESS"] != nil {
                return Self.log.notice("QA received \(inputs.map(\.absoluteString), privacy: .public), sheet \(self.model.intake?.id ?? "none", privacy: .public)")
            }
            #endif
            // The intake sheet belongs to the main window, which may be closed while jobs run.
            model.openMainWindow?()
            return
        }
        handOver(urls, to: running)
    }

    /// The Share extension's link files and temporary copies (SharedItems); other files pass through. Copies go to the
    /// download folder, as a browser saves a picture.
    /// shortcut: a download folder on another volume is copied to on the main thread; move this off it if large shares
    /// to such folders show up.
    private func adoptShared(_ urls: [URL]) -> [URL] {
        let destination = model.settings.settings.downloadFolder
        let temporary = SharedItems.extensionTemporaryDirectory(appIdentifier: Bundle.main.bundleIdentifier ?? "app.nokren.Nokren")
        let adoption = SharedItems.adopt(urls, temporary: temporary, destination: destination)
        if !adoption.failed.isEmpty {
            Self.log.error("Couldn't move \(adoption.failed.count, privacy: .public) shared items to the download folder")
            let alert = NSAlert()
            alert.messageText = String(localized: "Couldn't save shared items to “\(destination.lastPathComponent)”")
            alert.informativeText = adoption.failed.map(\.lastPathComponent).joined(separator: "\n")
            alert.runModal()
        }
        return adoption.inputs
    }

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app.nokren.Nokren", category: "lifecycle")

    /// Running yt-dlp/ffmpeg would outlive the app: ask, then stop them and wait for the processes to exit.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = model.activeJobCount
        guard running > 0 else {
            model.history.freezeUnfinished(model.queue.jobs)
            return .terminateNow
        }
        let alert = NSAlert()
        alert.messageText = running == 1 ? String(localized: "A job is still running") : String(localized: "\(running) jobs are still running")
        alert.informativeText = String(localized: "Quitting cancels them. Partially downloaded files are removed.")
        alert.addButton(withTitle: String(localized: "Quit"))
        alert.addButton(withTitle: String(localized: "Keep Running"))
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        model.history.freezeUnfinished(model.queue.jobs)
        Task {
            await model.queue.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
