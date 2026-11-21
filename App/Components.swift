import AppKit
import NokrenCore
import QuickLookThumbnailing
import SwiftUI

/// Panel that frames the current intake (download or conversion) with a title and a footer of actions.
struct Card<Content: View, Actions: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .labelStyle(.titleAndIcon)
            content
            HStack {
                Spacer()
                actions
            }
        }
        .padding(18)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator.opacity(0.6)))
    }
}

/// Label column of the settings-style grids used in cards.
struct RowLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }
}

struct FolderButton: View {
    let url: URL
    let onPick: (URL) -> Void

    var body: some View {
        Button {
            if let picked = chooseFolder(startingAt: url) { onPick(picked) }
        } label: {
            HStack(spacing: 6) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .frame(width: 16, height: 16)
                Text(url.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .help(url.path)
        .accessibilityLabel("Destination folder: \(url.lastPathComponent)")
    }
}

@MainActor
func chooseFolder(startingAt url: URL?) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.prompt = "Choose"
    panel.directoryURL = url
    return panel.runModal() == .OK ? panel.url : nil
}

struct Thumbnail: View {
    let url: URL
    var size: CGFloat = 44
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .task(id: url) {
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: scale, representationTypes: .thumbnail)
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        }
        .accessibilityHidden(true)
    }
}

enum Formatting {
    static func bytes(_ value: Int64) -> String {
        value.formatted(.byteCount(style: .file))
    }

    static func duration(_ seconds: Int) -> String {
        seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    static func progress(_ progress: JobProgress) -> String {
        var parts: [String] = []
        if let phase = progress.phase { parts.append(phase) }
        if let fraction = progress.fraction, progress.phase == nil {
            parts.append(fraction.formatted(.percent.precision(.fractionLength(0))))
        }
        if let done = progress.bytesDone, let total = progress.bytesTotal, total > 1024, progress.phase == nil {
            parts.append("\(bytes(done)) of \(bytes(total))")
        }
        if let speed = progress.bytesPerSecond, progress.phase == nil { parts.append("\(bytes(Int64(speed)))/s") }
        if let eta = progress.secondsRemaining, progress.phase == nil { parts.append("\(duration(eta)) left") }
        if let index = progress.itemIndex, let count = progress.itemCount { parts.append("\(index) of \(count)") }
        return parts.isEmpty ? "Starting" : parts.joined(separator: " · ")
    }

    static func outcome(_ outcome: JobOutcome) -> String {
        if let input = outcome.inputBytes, let output = outcome.outputBytes, input > 0 {
            let change = Double(output - input) / Double(input)
            let sign = change > 0 ? "+" : "−"
            return "\(bytes(input)) → \(bytes(output))  \(sign)\(abs(change).formatted(.percent.precision(.fractionLength(0))))"
        }
        let names = outcome.outputs.map(\.pathExtension).filter { !$0.isEmpty }
        let size = outcome.outputBytes.map(bytes)
        return ([size] + [names.isEmpty ? nil : names.joined(separator: ", ").uppercased()]).compactMap { $0 }.joined(separator: " · ")
    }
}
