import AppKit
import NokrenCore

private final class GeneralPasteboard: LinkPasteboard {
    private let pasteboard = NSPasteboard.general

    /// Set once the contents were actually read (what the system prompts for under Ask).
    private(set) var didRead = false

    var changeCount: Int { pasteboard.changeCount }
    var itemCount: Int { pasteboard.pasteboardItems?.count ?? 0 }
    var types: [String] { pasteboard.pasteboardItems?.first?.types.map(\.rawValue) ?? [] }

    func string() -> String? {
        didRead = true
        return pasteboard.string(forType: .string)
    }

    func write(link: String, asURL: Bool) -> Int {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(link, forType: .string)
        if asURL { item.setString(link, forType: .URL) }
        // nspasteboard.org convention: tells clipboard managers which app put this here.
        item.setString(Bundle.main.bundleIdentifier ?? "app.nokren.Nokren", forType: NSPasteboard.PasteboardType("org.nspasteboard.source"))
        pasteboard.writeObjects([item])
        return pasteboard.changeCount
    }
}

/// macOS has no pasteboard-changed notification: this polls `changeCount` once a second and reads the item only
/// after `detectedPatterns` says it is probably a URL, which neither reads nor alerts.
@MainActor
final class ClipboardWatcher {
    var onCleaned: ((LinkCleaning) -> Void)?
    private let pasteboard = GeneralPasteboard()
    private var core: ClipboardLinkCleaner?
    private var timer: Timer?
    private var cleaner = LinkCleaner()
    private var checking = false
    private var askedThisLaunch = false

    var isRunning: Bool { timer != nil }

    func update(enabled: Bool, cleaner: LinkCleaner) {
        self.cleaner = cleaner
        if enabled, timer == nil {
            core = ClipboardLinkCleaner(startingAt: pasteboard.changeCount)
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            timer.tolerance = 0.5
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !enabled, let timer {
            timer.invalidate()
            self.timer = nil
            core = nil
        }
    }

    func skipCurrentChange() {
        core?.skipCurrentChange(pasteboard)
    }

    private func tick() {
        guard let core, !checking, core.hasNewChange(pasteboard) else { return }
        let behavior = NSPasteboard.general.accessBehavior
        guard behavior == .alwaysAllow || (!askedThisLaunch && behavior != .alwaysDeny) else {
            core.skipCurrentChange(pasteboard)
            return
        }
        checking = true
        let detectedAt = pasteboard.changeCount
        Task {
            defer { checking = false }
            let detected = try? await NSPasteboard.general.detectedPatterns(for: [\.probableWebURL])
            // Copied again while detecting: the verdict is about older contents. The next tick retries.
            guard pasteboard.changeCount == detectedAt else { return }
            guard detected?.contains(\.probableWebURL) == true else {
                core.skipCurrentChange(pasteboard)
                return
            }
            let outcome = core.process(pasteboard, cleaner: cleaner)
            if behavior != .alwaysAllow, pasteboard.didRead { askedThisLaunch = true }
            if case .cleaned(let result) = outcome {
                onCleaned?(result)
            }
        }
    }
}
