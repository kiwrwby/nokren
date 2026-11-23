import AppKit
import UniformTypeIdentifiers

@MainActor
enum Panels {
    static func chooseFolder(startingAt url: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = url
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseInputs() -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        // Everything the intake routes: images, audio and video, PDFs (the window and Finder accept the same).
        panel.allowedContentTypes = [.image, .audiovisualContent, .pdf, .folder]
        return panel.runModal() == .OK ? panel.urls : []
    }
}
