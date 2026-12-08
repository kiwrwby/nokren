import NokrenCore
import SwiftUI

/// The one builder behind the context menu, inspector, menu bar panel and File menu, so every surface offers the
/// same actions.
struct ResultMenu: View {
    let model: AppModel
    let files: [ResultFile]

    var body: some View {
        let usable = files.filter(\.isUsable)
        if usable.isEmpty {
            if let first = files.first {
                // A disabled line, so the menu says why there is nothing to do instead of being empty.
                Text(files.count == 1 ? Self.unavailableTitle(first) : String(localized: "\(files.count) Files Unavailable"))
            }
        } else {
            Button("Open", systemImage: "arrow.up.forward.app") { model.open(usable) }
            Button("Quick Look", systemImage: "eye") { model.quickLook(usable) }
            Button("Show in Finder", systemImage: "folder") { model.reveal(usable) }
            Divider()
            Button(usable.count == 1 ? "Copy File" : "Copy \(usable.count) Files", systemImage: "doc.on.doc") { model.copyFiles(usable) }
            Button(usable.count == 1 ? "Copy Path" : "Copy Paths", systemImage: "character.cursor.ibeam") { model.copyPaths(usable) }
            ShareLink(items: usable.map(\.url)) { Label("Share", systemImage: "square.and.arrow.up") }
            let operations = ResultOperation.allCases.map { ($0, $0.inputs(from: usable)) }.filter { !$0.1.isEmpty }
            if !operations.isEmpty {
                Divider()
                ForEach(operations, id: \.0) { operation, inputs in
                    Button(Self.title(operation, inputs), systemImage: Self.symbol(operation)) { model.process(operation, inputs) }
                }
            }
            let inputs = usable.map(\.url)
            if !model.presets(for: inputs).isEmpty {
                Menu("Apply Preset", systemImage: "square.stack") {
                    PresetMenuItems(model: model, inputs: inputs)
                }
            }
        }
    }

    static func unavailableTitle(_ file: ResultFile) -> String {
        switch file.availability {
        case .available, .moved: String(localized: "Available")
        case .missing: String(localized: "File Missing")
        case .volumeUnavailable(let volume): String(localized: "“\(volume)” Not Connected")
        case .noPermission: String(localized: "No Permission to Read")
        }
    }

    static func title(_ operation: ResultOperation, _ inputs: [URL]) -> String {
        let count = inputs.count
        switch operation {
        case .convertImage:
            return count == 1 ? String(localized: "Convert or Resize Image…") : String(localized: "Convert or Resize \(count) Images…")
        case .extractAudio:
            let allAudio = inputs.allSatisfy { InputClassifier.kind(of: $0) == .audio }
            if allAudio { return count == 1 ? String(localized: "Convert Audio…") : String(localized: "Convert \(count) Audio Files…") }
            return count == 1 ? String(localized: "Extract Audio…") : String(localized: "Extract Audio from \(count) Files…")
        case .convertVideo:
            return count == 1 ? String(localized: "Convert Video…") : String(localized: "Convert \(count) Videos…")
        case .transcribe:
            return count == 1 ? String(localized: "Transcribe…") : String(localized: "Transcribe \(count) Files…")
        case .convertToMarkdown:
            return count == 1 ? String(localized: "Convert to Markdown…") : String(localized: "Convert \(count) PDFs to Markdown…")
        }
    }

    static func symbol(_ operation: ResultOperation) -> String {
        switch operation {
        case .convertImage: "photo"
        case .extractAudio: "waveform"
        case .convertVideo: "film"
        case .transcribe: "captions.bubble"
        case .convertToMarkdown: "doc.richtext"
        }
    }
}

extension NSItemProvider {
    /// Offered as file contents (a copy, never a move); the suggested name keeps Finder from naming it after its type.
    static func result(_ url: URL) -> NSItemProvider? {
        let provider = NSItemProvider(contentsOf: url)
        provider?.suggestedName = url.deletingPathExtension().lastPathComponent
        return provider
    }
}
