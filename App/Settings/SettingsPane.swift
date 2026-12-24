import SwiftUI

/// The raw value is saved, so the window reopens where it was left.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general, downloads, links, transcription, documents, presets, browser, tools

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .general: "General"
        case .downloads: "Downloads"
        case .links: "Links"
        case .transcription: "Transcription"
        case .documents: "Documents"
        case .presets: "Presets"
        case .browser: "Browser Extension"
        case .tools: "Tools"
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .downloads: "arrow.down.circle"
        case .links: "link"
        case .transcription: "captions.bubble"
        case .documents: "doc.text"
        case .presets: "square.stack"
        case .browser: "puzzlepiece.extension"
        case .tools: "wrench.and.screwdriver"
        }
    }
}
