import AppKit
import SwiftUI

/// Destination chip: shows the folder, offers the choices that make sense for it.
struct FolderPill: View {
    let folder: URL?
    /// Shown when `folder` is nil (e.g. "Next to originals").
    var placeholder: String = "Choose Folder"
    var allowsPlaceholder = false
    let onChange: (URL?) -> Void

    var body: some View {
        PillMenu(folder?.lastPathComponent ?? placeholder, systemImage: "folder") {
            if allowsPlaceholder {
                Button(placeholder, action: clear)
                Divider()
            }
            Button("Choose Folder…", action: choose)
            if let folder {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            }
        }
        .help(folder?.path ?? placeholder)
        .accessibilityLabel("Save to \(folder?.lastPathComponent ?? placeholder)")
    }

    private func clear() { onChange(nil) }

    private func choose() {
        if let picked = Panels.chooseFolder(startingAt: folder) { onChange(picked) }
    }
}
