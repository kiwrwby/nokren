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
    /// nil on success.
    public var failure: String?
    public var spec: JobSpec
}

/// Finished jobs, newest first, persisted to Application Support so they survive relaunch.
@MainActor
@Observable
public final class HistoryStore {
    public private(set) var entries: [HistoryEntry] = []

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let limit: Int

    public static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "Nokren/history.json")
    }

    public init(fileURL: URL = HistoryStore.defaultURL, limit: Int = 300) {
        self.fileURL = fileURL
        self.limit = limit
        if let data = try? Data(contentsOf: fileURL) {
            entries = (try? JSONDecoder().decode([HistoryEntry].self, from: data)) ?? []
        }
    }

    public func record(_ job: Job) {
        let kind: HistoryEntry.Kind = if case .download = job.spec { .download } else { .image }
        var entry = HistoryEntry(id: job.id, kind: kind, title: job.title, finishedAt: Date(), outputs: [], failure: nil, spec: job.spec)
        switch job.state {
        case .succeeded(let outcome):
            entry.outputs = outcome.outputs
            entry.outputBytes = outcome.outputBytes
        case .failed(let failure):
            entry.failure = failure.message
        default:
            return
        }
        entries.insert(entry, at: 0)
        if entries.count > limit { entries.removeLast(entries.count - limit) }
        save()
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

    private func save() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: fileURL, options: .atomic)
        } catch {
            // History is a convenience; a failed write must not fail the job.
            print("Nokren: couldn't save history: \(error.localizedDescription)")
        }
    }
}
