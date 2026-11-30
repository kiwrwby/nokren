import AppKit
import SwiftUI

struct FolderMenu: View {
    let folder: URL?
    var placeholder: LocalizedStringResource = "Choose Folder"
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
            Label(folder?.lastPathComponent ?? String(localized: placeholder), systemImage: "folder")
        }
        .fixedSize()
        .help(folder?.path ?? String(localized: placeholder))
        .accessibilityLabel("Save to \(folder?.lastPathComponent ?? String(localized: placeholder))")
    }

    private func clear() { onChange(nil) }

    private func choose() {
        if let picked = Panels.chooseFolder(startingAt: folder) { onChange(picked) }
    }
}
