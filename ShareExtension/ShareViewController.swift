import AppKit
import ImageIO
import UniformTypeIdentifiers
import os

/// Share › Nokren. Hands what was shared to the Nokren app this extension is embedded in, which opens it as it opens
/// files from Finder: its intake sheets, presets and job queue take over, so there are no options here.
///
/// macOS runs share extensions sandboxed, and the only way to the app without a Team ID app group is LaunchServices,
/// which checks that the app claims every document it opens:
/// - files on disk go by path;
/// - web links go in one `.nokrenlinks` file, a type the app owns (a `.webloc` written in a sandbox makes Gatekeeper
///   ask before it opens);
/// - content that isn't a file yet, and files in another app's container or temporary folder (results are written
///   next to their source), are copied to this extension's temporary folder. The app moves them out
///   (`SharedItems.adopt`); what it never took is removed here a day later.
@objc(ShareViewController)
final class ShareViewController: NSViewController {
    private static let supported: [UTType] = [.image, .audiovisualContent, .pdf, .folder]

    /// Nokren.app/Contents/PlugIns/NokrenShare.appex
    private let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private let message = NSTextField(wrappingLabelWithString: "")

    override func loadView() {
        let close = NSButton(title: String(localized: "OK"), target: self, action: #selector(cancel))
        close.keyEquivalent = "\r"
        let stack = NSStackView(views: [message, close])
        stack.orientation = .vertical
        stack.alignment = .trailing
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        message.preferredMaxLayoutWidth = 320
        stack.isHidden = true
        view = stack
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let providers = ((extensionContext?.inputItems as? [NSExtensionItem]) ?? []).flatMap { $0.attachments ?? [] }
        Task {
            Copies.removeStaleCopies()
            let items = await collect(providers)
            guard !items.isEmpty else {
                return show(String(localized: "Nothing here can be opened in Nokren. Share images, audio, video, PDFs or web links."))
            }
            Copies.log.notice("Handing \(items.count, privacy: .public) of \(providers.count, privacy: .public) shared items to Nokren")
            do {
                try await NSWorkspace.shared.open(items, withApplicationAt: app, configuration: configuration)
                extensionContext?.completeRequest(returningItems: nil)
            } catch {
                Copies.log.error("Hand-over failed: \(error.localizedDescription, privacy: .public)")
                show(String(localized: "Nokren couldn't open what you shared.") + "\n" + error.localizedDescription)
            }
        }
    }

    private var configuration: NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        #if DEBUG
        // scripts/qa/isolated-app.sh sets this in QA copies, which must not take focus from the person at the Mac.
        configuration.activates = Bundle.main.object(forInfoDictionaryKey: "NokrenQABackground") == nil
        #endif
        return configuration
    }

    private func show(_ text: String) {
        message.stringValue = text
        view.isHidden = false
        preferredContentSize = view.fittingSize
    }

    @objc private func cancel() {
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }

    // MARK: Collecting

    /// Files and copies in the order they were shared, then one link file for every web link.
    private func collect(_ providers: [NSItemProvider]) async -> [URL] {
        var files: [URL] = []
        var links: [String] = []
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                guard let url = await loadURL(provider, type: .fileURL) else { continue }
                if let file = Copies.needsCopy(url) ? Copies.copy(url, named: url.lastPathComponent) : url { files.append(file) }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                if let url = await loadURL(provider, type: .url), ["http", "https"].contains(url.scheme?.lowercased()) {
                    links.append(url.absoluteString)
                }
            } else if let file = await loadContent(provider) {
                files.append(file)
            }
        }
        if !links.isEmpty, let data = try? JSONSerialization.data(withJSONObject: ["links": links]),
           let list = Copies.write(data, named: "Shared Links.nokrenlinks") {
            files.append(list)
        }
        return files
    }

    private func loadURL(_ provider: NSItemProvider, type: UTType) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier) { item, error in
                if let error { Copies.log.error("Couldn't load a \(type.identifier, privacy: .public): \(error.localizedDescription, privacy: .public)") }
                continuation.resume(returning: (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
            }
        }
    }

    /// A picture, recording or PDF that is only data. The provider's file exists only inside its callback, so it is
    /// copied there.
    private func loadContent(_ provider: NSItemProvider) async -> URL? {
        let types = provider.registeredTypeIdentifiers.compactMap(UTType.init)
        let name = provider.suggestedName ?? String(localized: "Shared Item")
        if let type = types.first(where: { type in type.preferredFilenameExtension != nil && Self.supported.contains { type.conforms(to: $0) } }) {
            return await withCheckedContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { file, error in
                    if let error { Copies.log.error("Couldn't load \(type.identifier, privacy: .public): \(error.localizedDescription, privacy: .public)") }
                    continuation.resume(returning: file.flatMap { Copies.copy($0, named: Copies.name(name, type: type)) })
                }
            }
        }
        // Some hosts offer only the abstract public.image: encoded image bytes, or an archived NSImage (AppKit apps
        // sharing an image object), which is saved as PNG.
        guard types.contains(where: { $0.conforms(to: .image) }) else { return nil }
        return await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                guard let data else { return continuation.resume(returning: nil) }
                if let source = CGImageSourceCreateWithData(data as CFData, nil), let identifier = CGImageSourceGetType(source),
                   let type = UTType(identifier as String) {
                    return continuation.resume(returning: Copies.write(data, named: Copies.name(name, type: type)))
                }
                let image = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSImage.self, from: data)
                let png = image?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
                continuation.resume(returning: png.flatMap { Copies.write($0, named: Copies.name(name, type: .png)) })
            }
        }
    }
}

/// Temporary copies, written from item providers' callbacks on their own queues: not on the main actor.
private enum Copies {
    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app.nokren.Nokren.Share", category: "share")

    static func name(_ base: String, type: UTType) -> String {
        let stem = (base as NSString).deletingPathExtension
        return type.preferredFilenameExtension.map { "\(stem).\($0)" } ?? stem
    }

    static let realHome: String = {
        guard let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir else { return NSHomeDirectory() }
        return String(cString: dir)
    }()

    /// Places the user doesn't see and other apps clear: results written next to such a file would be lost or
    /// land inside another app's data.
    static func needsCopy(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return [realHome + "/Library/Containers/", realHome + "/Library/Group Containers/", "/private/var/folders/", "/var/folders/"]
            .contains { path.hasPrefix($0) }
    }

    /// Each copy gets a folder of its own, so names never collide; the app removes the folder with the file.
    static func itemFolder() -> URL? {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        } catch {
            log.error("Couldn't create a temporary folder: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func copy(_ file: URL, named name: String) -> URL? {
        guard let target = itemFolder()?.appending(path: name) else { return nil }
        do {
            try FileManager.default.copyItem(at: file, to: target)
            return target
        } catch {
            log.error("Couldn't copy a shared file: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func write(_ data: Data, named name: String) -> URL? {
        guard let target = itemFolder()?.appending(path: name) else { return nil }
        do {
            try data.write(to: target)
            return target
        } catch {
            log.error("Couldn't write a shared item: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Copies the app never took (it wasn't running and failed to start, the hand-over failed).
    static func removeStaleCopies() {
        let folder = FileManager.default.temporaryDirectory
        let cutoff = Date(timeIntervalSinceNow: -24 * 60 * 60)
        let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for entry in entries where ((try? entry.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantFuture) < cutoff {
            try? FileManager.default.removeItem(at: entry)
        }
    }
}
