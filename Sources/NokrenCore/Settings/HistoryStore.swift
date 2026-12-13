import Foundation
import Observation

public struct HistoryEntry: Codable, Sendable, Identifiable, Equatable {
    public enum Kind: String, Codable, Sendable { case download, image }

    public var id: UUID
    public var kind: Kind
    public var title: String
    public var finishedAt: Date
    public var outputs: [URL]
    public var outputBytes: Int64?
    /// Transcription: the language of the speech and Whisper's confidence when it detected it.
    public var language: String?
    public var languageConfidence: Double?
    /// Transcription with speaker labels: how many people the labels tell apart.
    public var speakers: Int?
    public var failure: String?
    public var spec: JobSpec
    /// Absent in history written before 2026-11.
    public var origin: UUID?
    /// `ResultFile.bookmark` per output, in order, so renamed or moved outputs can be found again.
    /// shortcut: only the first `bookmarkLimit` outputs get one; raise it if long playlists need rename tracking.
    public var bookmarks: [Data]?
    /// Set for a job that never ended by itself. `failure` is set too, so a version that doesn't know this field shows it
    /// as failed, never as done.
    public var interruption: Interruption?
    /// `Job.followUps` of a job that didn't succeed: Retry goes on with the chain.
    public var followUps: [OperationPreset.Step]?

    static let bookmarkLimit = 4

    public enum Interruption: String, Codable, Sendable {
        /// Nokren quit or crashed while the job waited, or while it ran.
        case notStarted, unfinished
        /// The person stopped it.
        case stopped

        var message: String {
            switch self {
            case .notStarted: String(localized: "Nokren quit before this job started.")
            case .unfinished: String(localized: "Nokren quit before this job finished.")
            case .stopped: String(localized: "This job was stopped before it finished.")
            }
        }
    }
}

/// A job that has no history entry yet: waiting, running or stopped.
private struct UnfinishedJob: Codable, Sendable {
    var id: UUID
    var title: String
    var createdAt: Date
    var spec: JobSpec
    var origin: UUID?
    var followUps: [OperationPreset.Step]
    var interruption: HistoryEntry.Interruption

    @MainActor
    init?(_ job: Job) {
        switch job.state {
        case .queued: interruption = .notStarted
        case .running: interruption = .unfinished
        case .cancelled: interruption = .stopped
        case .succeeded, .failed: return nil
        }
        (id, title, createdAt, spec, origin, followUps) = (job.id, job.title, job.createdAt, job.spec, job.origin, job.followUps)
    }
}

/// Finished jobs in `history.json`, and the ones that haven't finished in `unfinished.json`, which a later start turns into
/// entries (`restoreUnfinished`). Two files, because a version that reads only the first must not take a job without a
/// failure for a success.
@MainActor
@Observable
public final class HistoryStore {
    public private(set) var entries: [HistoryEntry] = []

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let unfinishedURL: URL
    @ObservationIgnored private let limit: Int
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var frozen = false
    @ObservationIgnored private var trackedJobs: (() -> [Job])?
    @ObservationIgnored private var lastTracked: ContinuousClock.Instant?
    /// Interrupted entries don't push finished ones out, and are bounded on their own.
    static let interruptedLimit = 1000

    public static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "Nokren/history.json")
    }

    public init(fileURL: URL = HistoryStore.defaultURL, limit: Int = 300) {
        self.fileURL = fileURL
        self.limit = limit
        unfinishedURL = fileURL.deletingLastPathComponent().appending(path: "unfinished.json")
        guard let data = try? Data(contentsOf: fileURL) else { return }
        do {
            var seen = Set<UUID>()
            // Earlier versions wrote a retried job once per attempt; the newest one comes first.
            entries = try JSONDecoder().decode(LossyArray<HistoryEntry>.self, from: data).elements.filter { seen.insert($0.id).inserted }
        } catch {
            // The next save would replace it.
            try? data.write(to: fileURL.deletingPathExtension().appendingPathExtension("unreadable.json"), options: .atomic)
        }
    }

    // MARK: Unfinished jobs

    /// Writes down which of `jobs` haven't finished: right after a lone change, at most twice a second in a busy batch. A job
    /// that has finished since the last write is sorted out by `restoreUnfinished`.
    public func trackUnfinished(_ jobs: @escaping () -> [Job]) {
        restoreUnfinished()
        guard !frozen else { return }
        let scheduled = trackedJobs != nil
        trackedJobs = jobs
        guard !scheduled else { return }
        let wait = lastTracked.map { $0 + .milliseconds(500) - .now } ?? .zero
        Task {
            if wait > .zero { try? await Task.sleep(for: wait) }
            self.saveUnfinished()
        }
    }

    /// Without waiting: a chain's next step must not be lost with its finished predecessor already in the history.
    public func flushUnfinished() { saveUnfinished() }

    /// Right before quitting stops the jobs: they were interrupted, not stopped by the person.
    public func freezeUnfinished(_ jobs: [Job]) {
        restoreUnfinished()
        trackedJobs = { jobs }
        saveUnfinished()
        frozen = true
    }

    private func saveUnfinished() {
        guard let jobs = trackedJobs?(), !frozen else { return }
        trackedJobs = nil
        lastTracked = .now
        let unfinished = jobs.compactMap(UnfinishedJob.init)
        if unfinished.isEmpty {
            try? FileManager.default.removeItem(at: unfinishedURL)
        } else {
            write(unfinished, to: unfinishedURL)
        }
    }

    /// Jobs an earlier run left unfinished become entries the person can retry; nothing starts by itself. Only for the one
    /// process that runs jobs: another instance would take the jobs of the running one for interrupted.
    public func restoreUnfinished() {
        guard !restored else { return }
        restored = true
        guard let data = try? Data(contentsOf: unfinishedURL) else { return }
        let known = Set(entries.map(\.id))
        let interrupted = ((try? JSONDecoder().decode(LossyArray<UnfinishedJob>.self, from: data))?.elements ?? [])
            // The entry is written before the job leaves this list, so a crash in between leaves it in both.
            .filter { !known.contains($0.id) }
            .map { job in
                HistoryEntry(id: job.id, kind: HistoryEntry.kind(of: job.spec), title: job.title, finishedAt: job.createdAt, outputs: [],
                             failure: job.interruption.message, spec: job.spec, origin: job.origin, interruption: job.interruption,
                             followUps: job.followUps.isEmpty ? nil : job.followUps)
            }
        if !interrupted.isEmpty {
            entries.insert(contentsOf: interrupted.reversed(), at: 0)
            trim()
            guard save() else { return }
        }
        try? FileManager.default.removeItem(at: unfinishedURL)
    }

    // MARK: Entries

    public func record(_ job: Job) {
        var entry = HistoryEntry(id: job.id, kind: HistoryEntry.kind(of: job.spec), title: job.title, finishedAt: Date(), outputs: [], failure: nil, spec: job.spec, origin: job.origin)
        switch job.state {
        case .succeeded(let outcome):
            entry.outputs = outcome.outputs
            entry.outputBytes = outcome.outputBytes
            entry.language = outcome.language
            entry.languageConfidence = outcome.languageConfidence
            entry.speakers = outcome.speakers
            entry.bookmarks = outcome.outputs.prefix(HistoryEntry.bookmarkLimit).map { ResultFile.bookmark(for: $0) ?? Data() }
        case .failed(let failure):
            entry.failure = failure.message
            entry.followUps = job.followUps.isEmpty ? nil : job.followUps
        default:
            return
        }
        // A retried job finishes again under the same id: its entry is replaced, not added.
        entries.removeAll { $0.id == job.id }
        entries.insert(entry, at: 0)
        trim()
        save()
    }

    private func trim() {
        var finished = 0, interrupted = 0
        entries.removeAll { entry in
            if entry.interruption != nil {
                interrupted += 1
                return interrupted > Self.interruptedLimit
            }
            finished += 1
            return finished > limit
        }
    }

    public func remove(_ ids: Set<UUID>) {
        let before = entries.count
        entries.removeAll { ids.contains($0.id) }
        if entries.count != before { save() }
    }

    public func clear() {
        entries = []
        save()
    }

    @discardableResult
    private func save() -> Bool { write(entries, to: fileURL) }

    @discardableResult
    private func write(_ value: some Encodable, to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
            return true
        } catch {
            // History is a convenience; a failed write must not fail the job.
            print("Nokren: couldn't save \(url.lastPathComponent): \(error.localizedDescription)")
            return false
        }
    }
}

private extension HistoryEntry {
    static func kind(of spec: JobSpec) -> Kind {
        if case .download = spec { .download } else { .image }
    }
}
