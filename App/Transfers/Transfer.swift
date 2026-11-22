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

    var isDownload: Bool {
        if case .download = spec { true } else { false }
    }

    /// Media jobs preview their result like conversions; the glyph differs by purpose.
    var isAudioExtraction: Bool {
        if case .convertMedia(let request) = spec { request.options.purpose == .extractAudio } else { false }
    }

    var outputs: [URL] { outcome?.outputs ?? [] }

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
    init(job: Job) {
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
                  outcome: outcome, failure: failure, date: job.createdAt, isLive: true)
    }

    init(entry: HistoryEntry) {
        let failed = entry.failure != nil
        self.init(
            id: entry.id, spec: entry.spec, title: entry.title, status: failed ? .failed : .done, progress: nil,
            outcome: failed ? nil : JobOutcome(outputs: entry.outputs, outputBytes: entry.outputBytes),
            failure: entry.failure.map { JobFailure(message: $0, log: []) },
            date: entry.finishedAt, isLive: false
        )
    }
}
