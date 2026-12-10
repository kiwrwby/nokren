import AppKit
import NokrenCore
import Quartz
import SwiftUI

/// Files dropped on the menu bar item or its popover, waiting for the user to pick an operation. Popover UI state only:
/// the jobs they become live in `AppModel.queue`.
@MainActor
@Observable
final class MenuBarTray {
    var inputs: [URL] = []

    func add(_ urls: [URL]) {
        inputs += urls.filter { !inputs.contains($0) }
    }
}

/// The menu bar item. An `NSStatusItem` with an `NSPopover` instead of SwiftUI's `MenuBarExtra`, which can't take
/// files dropped on its icon. The popover's SwiftUI content is created when it opens and released when it closes, so
/// an idle Nokren runs no view updates for it; the icon and the Dock badge follow `activeJobCount` through
/// Observation, without polling.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate, NSWindowDelegate, NSDraggingDestination {
    private let model: AppModel
    private let tray = MenuBarTray()
    private let popover = NSPopover()
    private var item: NSStatusItem?
    private var activeCount = -1
    private var visibility: NSKeyValueObservation?

    init(model: AppModel) {
        self.model = model
        super.init()
        popover.behavior = .transient
        popover.delegate = self
        setVisible(UserDefaults.standard.showsMenuBarExtra)
        // Settings › General › Show in menu bar writes the key through @AppStorage.
        visibility = UserDefaults.standard.observe(\.showsMenuBarExtra, options: [.new]) { [weak self] defaults, _ in
            let visible = defaults.showsMenuBarExtra
            Task { @MainActor in self?.setVisible(visible) }
        }
        followActiveJobs()
        #if DEBUG
        // GUI checks can't drag onto the icon without the user's mouse; scripts/qa puts files in the tray this way.
        if let paths = ProcessInfo.processInfo.environment["NOKREN_QA_TRAY"] {
            tray.add(paths.split(separator: ":").map { URL(filePath: String($0)) })
        }
        // The same for the popover's preset buttons: NOKREN_QA_PRESET names the preset to run on the tray's files.
        if let name = ProcessInfo.processInfo.environment["NOKREN_QA_PRESET"], let preset = model.presets.first(where: { $0.name == name }) {
            model.apply(preset, to: tray.inputs, background: true)
        }
        #endif
    }

    private func setVisible(_ visible: Bool) {
        if visible, item == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.target = self
            item.button?.action = #selector(togglePopover)
            // NSWindow sends dragging messages it gets to its delegate; the status bar window has none of its own.
            if let window = item.button?.window, window.delegate == nil {
                window.registerForDraggedTypes([.fileURL, .URL, .string])
                window.delegate = self
            }
            self.item = item
            activeCount = -1
            updateIcon()
        } else if !visible, let item {
            popover.performClose(nil)
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        }
    }

    // MARK: Icon and Dock badge

    private func followActiveJobs() {
        withObservationTracking {
            _ = model.activeJobCount
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.updateIcon()
                self?.followActiveJobs()
            }
        }
        updateIcon()
    }

    /// Also when the window is closed: background jobs keep the badge current.
    private func updateIcon() {
        let count = model.activeJobCount
        guard count != activeCount else { return }
        activeCount = count
        NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
        guard let button = item?.button else { return }
        let image = NSImage(systemSymbolName: count > 0 ? "arrow.down.circle.fill" : "arrow.down.circle", accessibilityDescription: nil)
        image?.isTemplate = true
        button.image = image
        // Without a label VoiceOver reads the symbol's name ("Arrow Down Circle").
        button.setAccessibilityLabel(count > 0 ? String(localized: "Nokren, \(count) active") : "Nokren")
    }

    // MARK: Popover

    @objc private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            // A click makes the popover key so its field takes typing; opened while dragging or by an assistive
            // press, it leaves the frontmost app alone.
            let type = NSApp.currentEvent?.type
            show(activating: type == .leftMouseUp || type == .leftMouseDown || type == .keyDown)
        }
    }

    private func show(activating: Bool) {
        guard let button = item?.button, !popover.isShown else { return }
        if popover.contentViewController == nil {
            let host = NSHostingController(rootView: MenuBarPanel(tray: tray, close: { [weak self] in self?.popover.performClose(nil) })
                .environment(model))
            host.sizingOptions = .preferredContentSize
            popover.contentViewController = host
        }
        if activating { NSApp.activate() }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    /// Quick Look's panel is a window of its own; clicking it must not close the popover it previews from.
    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        !(QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible)
    }

    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
    }

    // MARK: Drops on the icon

    func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !Self.inputs(from: sender.draggingPasteboard).isEmpty else { return [] }
        show(activating: false)
        return .copy
    }

    func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let inputs = Self.inputs(from: sender.draggingPasteboard)
        guard !inputs.isEmpty else { return false }
        tray.add(inputs)
        show(activating: false)
        return true
    }

    /// File URLs and web links; text is searched for links as the window's paste does.
    static func inputs(from pasteboard: NSPasteboard) -> [URL] {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
        let files = urls.filter(\.isFileURL)
        let text = urls.filter { !$0.isFileURL }.map(\.absoluteString) + [pasteboard.string(forType: .string) ?? ""]
        return files + InputClassifier.links(in: text.joined(separator: " "))
    }
}

extension UserDefaults {
    /// Key-value observable under the name `@AppStorage("showsMenuBarExtra")` writes.
    @objc dynamic var showsMenuBarExtra: Bool {
        object(forKey: "showsMenuBarExtra") as? Bool ?? true
    }
}
