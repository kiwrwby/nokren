import NokrenCore

extension DocumentOptions.Preset {
    var displayName: String {
        switch self {
        case .fast: String(localized: "Fast")
        case .balanced: String(localized: "Balanced")
        case .agent: String(localized: "Agent-Ready")
        }
    }

    var summary: String {
        switch self {
        case .fast:
            String(localized: "Text layer only: headings, lists, paragraphs and reading order. Scanned pages are reported, not read.")
        case .balanced:
            String(localized: "Adds OCR for scanned pages, tables and bold section titles. One Markdown file.")
        case .agent:
            String(localized: "Balanced, as a folder: document.md, index.json, manifest.json and section chunks with page references.")
        }
    }
}
