import AppKit
import NokrenCore

/// Finder "Quick Actions → Convert with Nokren". Services are delivered to this process, so they share
/// JobQueue, settings and history with the window; there is no second conversion engine.
/// Registered by AppDelegate from the NSServices entries in Info.plist.
@MainActor
final class ServiceProvider: NSObject {
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    /// Converts immediately with the saved image preset. Originals are never touched; collisions get
    /// Finder-style "name 2" names from OutputFile.place.
    @objc func convertImages(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        let images = Self.imageFiles(from: pasteboard)
        guard !images.isEmpty else {
            error?.pointee = "The selection contains no image files." as NSString
            return
        }
        model.startQuickConversions(images)
    }

    /// Opens the add-images sheet preloaded with the selection, for changing format, size and destination first.
    @objc func convertImagesWithOptions(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        let images = Self.imageFiles(from: pasteboard)
        guard !images.isEmpty else {
            error?.pointee = "The selection contains no image files." as NSString
            return
        }
        model.openMainWindow?()
        NSApp.activate(ignoringOtherApps: true)
        model.receive(images)
    }

    /// "Convert to Markdown with Nokren": saved document options, straight into the queue.
    @objc func convertDocuments(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let documents = urls.filter { InputClassifier.kind(of: $0) == .document }
        guard !documents.isEmpty else {
            error?.pointee = "The selection contains no PDF files." as NSString
            return
        }
        model.startQuickDocumentConversions(documents)
    }

    static func imageFiles(from pasteboard: NSPasteboard) -> [URL] {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        return urls.filter { InputClassifier.kind(of: $0) == .image }
    }
}
