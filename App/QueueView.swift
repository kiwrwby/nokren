import AppKit
import NokrenCore
import SwiftUI

struct QueueView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let jobs = model.queue.jobs.reversed()
        let live = Set(model.queue.jobs.map(\.id))
        let recent = model.history.entries.filter { !live.contains($0.id) }.prefix(50)

        if jobs.isEmpty && recent.isEmpty {
            ContentUnavailableView("No jobs yet", systemImage: "tray", description: Text("Downloads and conversions appear here."))
                .frame(maxHeight: .infinity)
        } else {
            List {
                if !jobs.isEmpty {
                    Section("Queue") {
                        ForEach(jobs) { JobRow(job: $0) }
                    }
                }
                if !recent.isEmpty {
                    Section {
                        ForEach(recent) { HistoryRow(entry: $0) }
                    } header: {
                        HStack {
                            Text("Recent")
                            Spacer()
                            Button("Clear") { model.history.clear() }
                                .buttonStyle(.borderless)
                                .font(.caption)
                        }
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
    }
}

private struct KindIcon: View {
    let spec: JobSpec

    var body: some View {
        Image(systemName: isDownload ? "arrow.down" : "photo")
            .font(.system(size: 13, weight: .medium))
            .frame(width: 28, height: 28)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .foregroundStyle(.secondary)
            .accessibilityLabel(isDownload ? "Download" : "Image conversion")
    }

    private var isDownload: Bool {
        if case .download = spec { true } else { false }
    }
}

struct JobRow: View {
    @Environment(AppModel.self) private var model
    let job: Job
    @State private var showingLog = false

    var body: some View {
        HStack(spacing: 12) {
            KindIcon(spec: job.spec)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                status
            }
            Spacer(minLength: 8)
            actions
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if let first = outputs.first { NSWorkspace.shared.open(first) } }
        .contextMenu { menu }
    }

    private var outputs: [URL] {
        if case .succeeded(let outcome) = job.state { outcome.outputs } else { [] }
    }

    @ViewBuilder private var status: some View {
        switch job.state {
        case .queued:
            Text("Waiting").font(.caption).foregroundStyle(.secondary)
        case .running(let progress):
            ProgressView(value: progress.fraction)
                .progressViewStyle(.linear)
                .tint(Color.nokrenAccent)
                .accessibilityLabel("Progress")
            Text(Formatting.progress(progress))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        case .succeeded(let outcome):
            Text(Formatting.outcome(outcome))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            ForEach(outcome.notes, id: \.self) { note in
                Label(note, systemImage: "info.circle").font(.caption).foregroundStyle(.orange)
            }
        case .failed(let failure):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(failure.message).font(.caption).foregroundStyle(.red).lineLimit(2)
                if !failure.log.isEmpty {
                    Button("Details") { showingLog = true }
                        .buttonStyle(.link)
                        .font(.caption)
                        .popover(isPresented: $showingLog) { LogView(lines: failure.log) }
                }
            }
        case .cancelled:
            Text("Cancelled").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var actions: some View {
        switch job.state {
        case .queued, .running:
            IconButton("Cancel", systemImage: "xmark") { model.queue.cancel(job) }
        case .failed, .cancelled:
            IconButton("Retry", systemImage: "arrow.clockwise") { model.queue.retry(job) }
        case .succeeded:
            if !outputs.isEmpty {
                IconButton("Show in Finder", systemImage: "magnifyingglass") {
                    NSWorkspace.shared.activateFileViewerSelecting(outputs)
                }
            }
        }
    }

    @ViewBuilder private var menu: some View {
        if !outputs.isEmpty {
            Button("Open") { outputs.forEach { NSWorkspace.shared.open($0) } }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(outputs) }
            Button("Copy Path") { copy(outputs.map(\.path).joined(separator: "\n")) }
        }
        if case .download(let request) = job.spec {
            Button("Copy Link") { copy(request.url.absoluteString) }
        }
        if !job.state.isFinished {
            Button("Cancel") { model.queue.cancel(job) }
        }
    }
}

struct HistoryRow: View {
    @Environment(AppModel.self) private var model
    let entry: HistoryEntry

    var body: some View {
        let existing = entry.outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
        HStack(spacing: 12) {
            KindIcon(spec: entry.spec)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).lineLimit(1).truncationMode(.middle)
                Group {
                    if let failure = entry.failure {
                        Text(failure).foregroundStyle(.red)
                    } else if existing.isEmpty, !entry.outputs.isEmpty {
                        Text("File moved or deleted")
                    } else {
                        Text(entry.finishedAt, format: .relative(presentation: .named))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            if entry.failure != nil {
                IconButton("Run Again", systemImage: "arrow.clockwise") { model.queue.enqueue(entry.spec) }
            } else if !existing.isEmpty {
                IconButton("Show in Finder", systemImage: "magnifyingglass") {
                    NSWorkspace.shared.activateFileViewerSelecting(existing)
                }
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if let first = existing.first { NSWorkspace.shared.open(first) } }
        .contextMenu {
            if !existing.isEmpty {
                Button("Open") { existing.forEach { NSWorkspace.shared.open($0) } }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(existing) }
            }
            Button("Run Again") { model.queue.enqueue(entry.spec) }
        }
    }
}

struct IconButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    init(_ title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage).labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .help(title)
    }
}

private struct LogView: View {
    let lines: [String]

    var body: some View {
        ScrollView {
            Text(lines.joined(separator: "\n"))
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .frame(width: 480, height: 240)
    }
}

private func copy(_ string: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(string, forType: .string)
}
