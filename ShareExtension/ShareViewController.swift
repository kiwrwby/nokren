import AppKit
import ImageIO
import Synchronization
import UniformTypeIdentifiers
import os

/// Share › Nokren. Hands what was shared to the Nokren app this extension is embedded in, which opens it as it opens
/// files from Finder: its intake sheets, presets and job queue take over, so there are no options here.
///
/// macOS runs share extensions sandboxed, and the only way to the app without a Team ID app group is LaunchServices,
/// which checks that the app claims every document it opens:
/// - files on disk go by path;
/// - web links go in `.nokrenlinks` files, a type the app owns (a `.webloc` written in a sandbox makes Gatekeeper
///   ask before it opens);
/// - content that isn't a file yet, and files in another app's container or temporary folder (results are written
///   next to their source), are copied to this extension's temporary folder (`SharedStaging`). The app moves them out
///   (`SharedItems.adopt`); what it never took is removed here a day later.
@objc(ShareViewController)
final class ShareViewController: NSViewController {
    /// Nokren.app/Contents/PlugIns/NokrenShare.appex
    private let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private let button = NSButton(title: String(localized: "Cancel"), target: nil, action: nil)
    /// Holds its folders' locks for as long as the extension runs.
    private let staging = SharedStaging()

    override func loadView() {
        button.target = self
        button.action = #selector(cancel)
        button.keyEquivalent = "\u{1b}"
        spinner.style = .spinning
        spinner.controlSize = .small
        let status = NSStackView(views: [spinner, message])
        let stack = NSStackView(views: [status, button])
        stack.orientation = .vertical
        stack.alignment = .trailing
        stack.translatesAutoresizingMaskIntoConstraints = false
        message.preferredMaxLayoutWidth = 320
        // Not `edgeInsets`: the stack's fitting width leaves them out. One width for every message, because the host
        // changes only the height once the view is up.
        view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalToConstant: message.preferredMaxLayoutWidth),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        view.isHidden = true
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Only `collect` uses them from here on.
        nonisolated(unsafe) let providers = ((extensionContext?.inputItems as? [NSExtensionItem]) ?? []).flatMap { $0.attachments ?? [] }
        // Most shares are through before anyone could read this.
        let waiting = Task {
            try await Task.sleep(for: .milliseconds(700))
            spinner.startAnimation(nil)
            show(String(localized: "Preparing"))
        }
        Task {
            Task.detached(priority: .utility) { SharedStaging.removeStale() }
            let content = SharedContent(staging: staging)
            let items = await content.collect(providers)
            waiting.cancel()
            guard !isCancelled else { return }
            let failure = content.failure.withLock { $0 }.map { String(localized: "Nokren couldn't open what you shared.") + "\n" + $0 }
            guard !items.isEmpty else {
                return fail(failure ?? String(localized: "Nothing here can be opened in Nokren. Share images, audio, video, PDFs or web links."))
            }
            SharedContent.log.notice("Handing \(items.count, privacy: .public) of \(providers.count, privacy: .public) shared items to Nokren")
            isHandedOver = true
            do {
                try await NSWorkspace.shared.open(items, withApplicationAt: app, configuration: configuration)
                if let failure { return fail(failure) }
                extensionContext?.completeRequest(returningItems: nil)
            } catch {
                SharedContent.log.error("Hand-over failed: \(error.localizedDescription, privacy: .public)")
                fail(String(localized: "Nokren couldn't open what you shared.") + "\n" + error.localizedDescription)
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
        resizing?.cancel()
        resizing = Task {
            // The host misses a size set while it is still presenting the view, even after `viewDidAppear`, and then shows
            // nothing at all. It doesn't say when it is ready, so the size is set again until the view has grown.
            for _ in 0..<50 {
                preferredContentSize = .zero
                preferredContentSize = view.fittingSize
                try await Task.sleep(for: .milliseconds(100))
                if view.frame.height > 0 { return }
            }
        }
    }

    private var resizing: Task<Void, any Error>?

    private func fail(_ text: String) {
        spinner.isHidden = true
        button.title = String(localized: "OK")
        button.keyEquivalent = "\r"
        show(text)
    }

    private var isCancelled = false
    /// From here on the staged items are the app's to take.
    private var isHandedOver = false

    @objc private func cancel() {
        isCancelled = true
        if !isHandedOver { staging.cancel() }
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }
}

/// Turns item providers into files the app can open. Off the main actor: it copies files and decodes images.
private final class SharedContent: Sendable {
    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app.nokren.Nokren.Share", category: "share")
    private static let supported: [UTType] = [.image, .audiovisualContent, .pdf, .folder]

    private let staging: SharedStaging
    /// Why the last item that couldn't be loaded or copied is missing from the ones that were.
    let failure = Mutex<String?>(nil)

    init(staging: SharedStaging) {
        self.staging = staging
    }

    /// Files and copies in the order they were shared, then the web links.
    @concurrent
    func collect(_ providers: [NSItemProvider]) async -> [URL] {
        var files: [URL] = []
        var links: [String] = []
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                guard let url = await loadURL(provider, type: .fileURL) else { continue }
                if let file = needsCopy(url) ? staged({ try staging.copy(url, named: url.lastPathComponent) }) : url { files.append(file) }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                if let url = await loadURL(provider, type: .url) { links.append(url.absoluteString) }
            } else if let file = await loadContent(provider) {
                files.append(file)
            }
        }
        return files + (staged { try staging.writeLinks(links, named: "Shared Links") } ?? [])
    }

    private func staged<Item>(_ stage: () throws -> Item?) -> Item? {
        do {
            return try stage()
        } catch {
            note(error)
            return nil
        }
    }

    private func note(_ error: (any Error)?) {
        guard let error else { return }
        Self.log.error("Couldn't take a shared item: \(error.localizedDescription, privacy: .public)")
        failure.withLock { $0 = error.localizedDescription }
    }

    /// Places the user doesn't see and other apps clear: results written next to such a file would be lost or
    /// land inside another app's data.
    private func needsCopy(_ url: URL) -> Bool {
        let home = getpwuid(getuid()).flatMap(\.pointee.pw_dir).map { String(cString: $0) } ?? NSHomeDirectory()
        let path = url.standardizedFileURL.path
        return [home + "/Library/Containers/", home + "/Library/Group Containers/", "/private/var/folders/", "/var/folders/"]
            .contains { path.hasPrefix($0) }
    }

    private func loadURL(_ provider: NSItemProvider, type: UTType) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier) { item, error in
                self.note(error)
                continuation.resume(returning: (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
            }
        }
    }

    /// A picture, recording or PDF that is only data. The provider's file exists only inside its callback, so it is
    /// copied there.
    private func loadContent(_ provider: NSItemProvider) async -> URL? {
        let types = provider.registeredTypeIdentifiers.compactMap(UTType.init)
        let suggested = provider.suggestedName ?? ""
        @Sendable func name(_ type: UTType) -> String {
            SharedStaging.fileName(suggested, type: type, fallback: String(localized: "Shared Item"))
        }
        if let type = types.first(where: { type in type.preferredFilenameExtension != nil && Self.supported.contains { type.conforms(to: $0) } }) {
            return await withCheckedContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { file, error in
                    self.note(error)
                    continuation.resume(returning: self.staged { try file.map { try self.staging.copy($0, named: name(type)) } })
                }
            }
        }
        // Some hosts offer only the abstract public.image: encoded image bytes, or an archived NSImage.
        guard types.contains(where: { $0.conforms(to: .image) }) else { return nil }
        let data = await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
                self.note(error)
                continuation.resume(returning: data)
            }
        }
        guard let data else { return nil }
        if let source = CGImageSourceCreateWithData(data as CFData, nil), let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String) {
            return staged { try staging.write(data, named: name(type)) }
        }
        return staged { try staging.writePNG(fromArchive: data, named: name(.png)) }
    }
}
