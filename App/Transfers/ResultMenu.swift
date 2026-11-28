import NokrenCore
import SwiftUI

/// Actions for result files, derived from what each file is rather than from the job that made it.
/// The one builder behind the table's context menu, the inspector's per-file menu, the menu bar panel and
/// the File menu, so every surface offers the same actions with the same names.
struct ResultMenu: View {
    let model: AppModel
    let files: [ResultFile]

    var body: some View {
        let usable = files.filter(\.isUsable)
        if usable.isEmpty {
            if let first = files.first {
                // A disabled line, so the menu says why there is nothing to do instead of being empty.
                Text(files.count == 1 ? Self.unavailableTitle(first) : "\(files.count) Files Unavailable")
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
        }
    }

    static func unavailableTitle(_ file: ResultFile) -> String {
        switch file.availability {
        case .available, .moved: "Available"
        case .missing: "File Missing"
        case .volumeUnavailable(let volume): "“\(volume)” Not Connected"
        case .noPermission: "No Permission to Read"
        }
    }

    static func title(_ operation: ResultOperation, _ inputs: [URL]) -> String {
        let count = inputs.count
        switch operation {
        case .convertImage:
            return count == 1 ? "Convert or Resize Image…" : "Convert or Resize \(count) Images…"
        case .extractAudio:
            let allAudio = inputs.allSatisfy { InputClassifier.kind(of: $0) == .audio }
            if allAudio { return count == 1 ? "Convert Audio…" : "Convert \(count) Audio Files…" }
            return count == 1 ? "Extract Audio…" : "Extract Audio from \(count) Files…"
        case .convertVideo:
            return count == 1 ? "Convert Video…" : "Convert \(count) Videos…"
        case .transcribe:
            return count == 1 ? "Transcribe…" : "Transcribe \(count) Files…"
        case .convertToMarkdown:
            return count == 1 ? "Convert to Markdown…" : "Convert \(count) PDFs to Markdown…"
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
    /// A result file for drags and Copy. Offered as file contents (a copy, never a move); the suggested
    /// name keeps Finder from naming the copy after its type ("WebP Image.webp"). Finder adds the
    /// extension itself, so it is left out.
    static func result(_ url: URL) -> NSItemProvider? {
        let provider = NSItemProvider(contentsOf: url)
        provider?.suggestedName = url.deletingPathExtension().lastPathComponent
        return provider
    }
}
