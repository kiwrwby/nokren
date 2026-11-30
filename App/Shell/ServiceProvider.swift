import AppKit
import NokrenCore

/// Services are delivered to this process, so they share JobQueue, settings and history with the window.
@MainActor
final class ServiceProvider: NSObject {
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    /// Images, audio, video and PDFs with the saved settings, without a window.
    @objc func convertFiles(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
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
        if model.startQuickJobs(Self.files(from: pasteboard), transcribe: true).isEmpty {
            error?.pointee = String(localized: "The selection contains no audio or video files.") as NSString
        }
    }

    static func files(from pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
}
