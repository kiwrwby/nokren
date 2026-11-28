import Foundation
import NokrenCore

/// One table row: a live job of this session or a finished one from history, flattened for display and sorting.
struct Transfer: Identifiable {
    enum Status: Equatable {
        case waiting, active, done, failed, cancelled
    }

    let id: UUID
    let spec: JobSpec
    let title: String
    let status: Status
    let progress: JobProgress?
    let outcome: JobOutcome?
    let failure: JobFailure?
    let date: Date
    let isLive: Bool
    /// The job whose result this one was started from.
    let origin: UUID?
    /// Outputs as last checked on disk; nil until the first check (or while not finished).
    let files: [ResultFile]?

    var isDownload: Bool {
        if case .download = spec { true } else { false }
    }

    /// Media jobs preview their result like conversions; the glyph differs by purpose.
    var isAudioExtraction: Bool {
        if case .convertMedia(let request) = spec { request.options.purpose == .extractAudio } else { false }
    }

    var outputs: [URL] { outcome?.outputs ?? [] }

    /// Finished, but none of its outputs can be used now. Still a success: the job did its work.
    var resultIsMissing: Bool {
        status == .done && files.map { !$0.isEmpty && !$0.contains(where: \.isUsable) } ?? false
    }

    var resultIsPartlyMissing: Bool {
        status == .done && !resultIsMissing && files?.contains { !$0.isUsable } == true
    }

    var source: String {
        switch spec {
        case .download(let request): request.url.absoluteString
        case .convertImage(let request): request.source.path
        case .convertMedia(let request): request.source.path
        case .transcribe(let request): request.source.path
        case .convertDocument(let request): request.source.path
        case .fetchDocument(let request): request.url.absoluteString
        case .convertArticle(let request): request.pageURL.absoluteString
        }
    }

    /// Converted images preview their result; running conversions preview their source.
    var preview: URL? {
        switch spec {
        case .convertImage(let request):
            if let files { return files.first(where: \.isUsable)?.url }
            return outputs.first ?? (isLive ? request.source : nil)
        default:
            return nil
        }
    }

    var fraction: Double? {
        switch status {
        case .done: 1
        case .active: progress?.fraction
        default: nil
        }
    }

    var sizeBytes: Int64? {
        if let bytes = outcome?.outputBytes { return bytes }
        return progress?.bytesTotal
    }

    var change: Double? { outcome.flatMap(Formatting.change) }

    var speed: Double? { status == .active ? progress?.bytesPerSecond : nil }

    var secondsRemaining: Int? { status == .active ? progress?.secondsRemaining : nil }

    // Non-optional keys for Table sorting.
    var sortSize: Int64 { sizeBytes ?? -1 }
    var sortProgress: Double { fraction ?? (status == .failed ? -1 : 0) }
}

extension Transfer {
    @MainActor
    init(job: Job, files: [ResultFile]? = nil) {
        var progress: JobProgress?
        var outcome: JobOutcome?
        var failure: JobFailure?
        let status: Status
        switch job.state {
        case .queued:
            status = .waiting
        case .running(let current):
            status = .active
            progress = current
        case .succeeded(let result):
            status = .done
            outcome = result
        case .failed(let reason):
            status = .failed
            failure = reason
        case .cancelled:
            status = .cancelled
        }
        self.init(id: job.id, spec: job.spec, title: job.title, status: status, progress: progress,
                  outcome: outcome, failure: failure, date: job.createdAt, isLive: true, origin: job.origin, files: files)
    }

    init(entry: HistoryEntry, files: [ResultFile]? = nil) {
        let failed = entry.failure != nil
        self.init(
            id: entry.id, spec: entry.spec, title: entry.title, status: failed ? .failed : .done, progress: nil,
            outcome: failed ? nil : JobOutcome(outputs: entry.outputs, outputBytes: entry.outputBytes),
            failure: entry.failure.map { JobFailure(message: $0, log: []) },
            date: entry.finishedAt, isLive: false, origin: entry.origin, files: files
        )
    }
}
