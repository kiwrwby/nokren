import NokrenCore

extension DocumentOptions.Preset {
    var displayName: String {
        switch self {
        case .fast: "Fast"
        case .balanced: "Balanced"
        case .agent: "Agent-Ready"
        }
    }

    var summary: String {
        switch self {
        case .fast:
            "Text layer only: headings, lists, paragraphs and reading order. Scanned pages are reported, not read."
        case .balanced:
            "Adds OCR for scanned pages, tables and bold section titles. One Markdown file."
        case .agent:
            "Balanced, as a folder: document.md, index.json, manifest.json and section chunks with page references."
        }
    }
}
