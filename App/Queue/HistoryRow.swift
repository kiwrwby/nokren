import NokrenCore
import SwiftUI

struct HistoryRow: View {
    @Environment(AppModel.self) private var model
    let entry: HistoryEntry

    var body: some View {
        let existing = entry.outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
        QueueRow(title: entry.title) {
            JobGlyph(spec: entry.spec, preview: entry.kind == .image ? existing.first : nil, badge: entry.failure == nil ? .done : .failed)
                .opacity(existing.isEmpty && entry.failure == nil ? 0.5 : 1)
        } detail: {
            HistoryDetail(entry: entry, isMissing: existing.isEmpty && !entry.outputs.isEmpty)
        } actions: { isHovering in
            if entry.failure != nil {
                IconButton("Run Again", systemImage: "arrow.clockwise", action: runAgain)
            } else if !existing.isEmpty {
                IconButton("Show in Finder", systemImage: "magnifyingglass") { model.reveal(existing) }
                    .opacity(isHovering ? 1 : 0)
            }
        }
        .onTapGesture(count: 2) { model.open(Array(existing.prefix(1))) }
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            if !existing.isEmpty {
                Button("Show in Finder") { model.reveal(existing) }
            }
            Button("Run Again", action: runAgain)
        }
        .contextMenu {
            if !existing.isEmpty {
                Button("Open") { model.open(existing) }
                Button("Show in Finder") { model.reveal(existing) }
            }
            Button("Run Again", action: runAgain)
        }
    }

    private func runAgain() {
        model.queue.enqueue(entry.spec)
    }
}
