import AppKit
import SwiftUI

struct FolderMenu: View {
    let folder: URL?
    var placeholder = "Choose Folder"
    var allowsPlaceholder = false
    let onChange: (URL?) -> Void

    var body: some View {
        Menu {
            if allowsPlaceholder {
                Button(placeholder, action: clear)
                Divider()
            }
            Button("Choose Folder…", action: choose)
            if let folder {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            }
        } label: {
            Label(folder?.lastPathComponent ?? placeholder, systemImage: "folder")
        }
        .fixedSize()
        .help(folder?.path ?? placeholder)
        .accessibilityLabel("Save to \(folder?.lastPathComponent ?? placeholder)")
    }

    private func clear() { onChange(nil) }

    private func choose() {
        if let picked = Panels.chooseFolder(startingAt: folder) { onChange(picked) }
    }
}
