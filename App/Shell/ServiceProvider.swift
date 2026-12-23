import AppKit
import NokrenCore

/// Services are delivered to this process, so they share JobQueue, settings and history with the window.
@MainActor
final class ServiceProvider: NSObject {
    private let model: AppModel
    /// The last app in front that isn't Nokren: the one a service is called from.
    private var caller = NSWorkspace.shared.frontmostApplication

    init(model: AppModel) {
        self.model = model
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(applicationActivated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    @objc private func applicationActivated(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app != .current else { return }
        caller = app
    }

    /// macOS brings Nokren to the front for every service, also for one that shows nothing.
    private func returnToCaller() {
        // Launched by the service, Nokren is in front before it can see who was; hiding brings that app back.
        guard let caller, caller != .current, !caller.isTerminated else { return NSApp.hide(nil) }
        NSApp.yieldActivation(to: caller)
        caller.activate(from: .current)
    }

    /// Images, audio, video and PDFs with the saved settings, without a window.
    @objc func convertFiles(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        defer { returnToCaller() }
        if model.startQuickJobs(Self.files(from: pasteboard)).isEmpty {
            error?.pointee = String(localized: "The selection contains no files Nokren can convert.") as NSString
        }
    }

    @objc func convertFilesWithOptions(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        let files = Self.files(from: pasteboard)
        guard !files.isEmpty else {
            error?.pointee = String(localized: "The selection contains no files Nokren can convert.") as NSString
            return
        }
        model.openMainWindow?()
        NSApp.activate(ignoringOtherApps: true)
        model.receive(files)
    }

    @objc func transcribeFiles(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        defer { returnToCaller() }
        if model.startQuickJobs(Self.files(from: pasteboard), transcribe: true).isEmpty {
            error?.pointee = String(localized: "The selection contains no audio or video files.") as NSString
        }
    }

    static func files(from pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
}
