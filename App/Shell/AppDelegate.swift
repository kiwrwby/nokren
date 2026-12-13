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
        if let running = Self.runningInstance { return handOver(urls, to: running) }
        let temporary = SharedItems.extensionTemporaryDirectory(appIdentifier: Bundle.main.bundleIdentifier ?? "app.nokren.Nokren")
        if SharedItems.needsAdoption(urls, temporary: temporary) { adopt(urls, temporary: temporary) } else { receive(urls) }
    }

    private func receive(_ inputs: [URL]) {
        model.receive(inputs)
        #if DEBUG
        // Headless QA runs (scripts/qa) read what arrived from the log; the window would take the user's screen.
        if ProcessInfo.processInfo.environment["NOKREN_QA_HEADLESS"] != nil {
            return Self.log.notice("QA received \(inputs.map(\.absoluteString), privacy: .public), sheet \(self.model.intake?.id ?? "none", privacy: .public)")
        }
        #endif
        // The intake sheet belongs to the main window, which may be closed while jobs run.
        model.openMainWindow?()
    }

    /// The last hand-over from the Share extension that is still being taken; each waits for the one before it.
    private var adoption: Task<Void, Never>?

    /// The Share extension's link files and temporary copies (SharedItems); other files pass through. Copies go to the
    /// download folder, as a browser saves a picture; it can be on another volume, so not on the main thread.
    private func adopt(_ urls: [URL], temporary: URL) {
        let destination = model.settings.settings.downloadFolder
        let previous = adoption
        adoption = Task {
            await withTaskCancellationHandler { await previous?.value } onCancel: { previous?.cancel() }
            let work = Task.detached { SharedItems.adopt(urls, temporary: temporary, destination: destination) }
            let adopted = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            if !adopted.inputs.isEmpty { receive(adopted.inputs) }
            guard !adopted.failures.isEmpty else { return }
            Self.log.error("Couldn't take \(adopted.failures.count, privacy: .public) shared items")
            #if DEBUG
            if ProcessInfo.processInfo.environment["NOKREN_QA_HEADLESS"] != nil { return }
            #endif
            let alert = NSAlert()
            alert.messageText = String(localized: "Some of what you shared couldn't be opened")
            alert.informativeText = adopted.failures.map { "\($0.name): \($0.reason)" }.joined(separator: "\n")
            alert.runModal()
        }
    }

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app.nokren.Nokren", category: "lifecycle")

    /// Running yt-dlp/ffmpeg would outlive the app: ask, then stop them and wait for the processes to exit.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = model.activeJobCount
        guard running > 0 else { return stopWork(then: sender) }
        let alert = NSAlert()
        alert.messageText = running == 1 ? String(localized: "A job is still running") : String(localized: "\(running) jobs are still running")
        alert.informativeText = running == 1 ? String(localized: "Quitting cancels it. Partially downloaded files are removed.")
            : String(localized: "Quitting cancels them. Partially downloaded files are removed.")
        alert.addButton(withTitle: String(localized: "Quit"))
        alert.addButton(withTitle: String(localized: "Keep Running"))
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        return stopWork(then: sender)
    }

    private func stopWork(then sender: NSApplication) -> NSApplication.TerminateReply {
        model.history.freezeUnfinished(model.queue.jobs)
        guard model.activeJobCount > 0 || adoption != nil else { return .terminateNow }
        adoption?.cancel()
        Task {
            await adoption?.value
            await model.queue.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
