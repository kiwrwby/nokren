import NokrenCore
import SwiftUI

struct JobRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let job: Job

    var body: some View {
        QueueRow(title: job.title) {
            JobGlyph(spec: job.spec, preview: preview, badge: badge)
        } detail: {
            JobDetail(state: job.state)
        } actions: { isHovering in
            switch job.state {
            case .queued, .running:
                IconButton("Cancel", systemImage: "xmark", action: cancel)
            case .failed, .cancelled:
                IconButton("Retry", systemImage: "arrow.clockwise", action: retry)
            case .succeeded:
                IconButton("Show in Finder", systemImage: "magnifyingglass", action: reveal)
                    .opacity(isHovering ? 1 : 0)
            }
        }
        .animation(Theme.motion(reduceMotion), value: badge)
        .onTapGesture(count: 2, perform: open)
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            switch job.state {
            case .queued, .running:
                Button("Cancel", action: cancel)
            case .failed, .cancelled:
                Button("Retry", action: retry)
            case .succeeded:
                Button("Open", action: open)
                Button("Show in Finder", action: reveal)
            }
        }
        .contextMenu {
            if !outputs.isEmpty {
                Button("Open", action: open)
                Button("Show in Finder", action: reveal)
                Button("Copy Path", action: copyPath)
            }
            if case .download(let request) = job.spec {
                Button("Copy Link") { model.copy(request.url.absoluteString) }
            }
            if !job.state.isFinished {
                Divider()
                Button("Cancel", action: cancel)
            }
        }
    }

    private var outputs: [URL] {
        if case .succeeded(let outcome) = job.state { outcome.outputs } else { [] }
    }

    /// Converted images show the result; everything else shows the source.
    private var preview: URL? {
        guard case .convertImage(let request) = job.spec else { return nil }
        return outputs.first ?? request.source
    }

    private var badge: JobGlyph.Badge? {
        switch job.state {
        case .succeeded: .done
        case .failed: .failed
        case .cancelled: .cancelled
        case .queued, .running: nil
        }
    }

    private func cancel() { model.queue.cancel(job) }
    private func retry() { model.queue.retry(job) }
    private func open() { model.open(Array(outputs.prefix(1))) }
    private func reveal() { model.reveal(outputs) }
    private func copyPath() { model.copy(outputs.map(\.path).joined(separator: "\n")) }
}
