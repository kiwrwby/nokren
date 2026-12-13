import Foundation
import Testing
@testable import NokrenCore

@MainActor
struct InterruptedJobTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "nokren-unfinished-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var file: URL { folder.appending(path: "history.json") }
    private var unfinished: URL { folder.appending(path: "unfinished.json") }

    private func image(_ name: String) -> JobSpec {
        .convertImage(ImageConversionRequest(source: URL(filePath: "/in/\(name)"), destinationDirectory: URL(filePath: "/out"), options: .init()))
    }

    /// Jobs named "hang" run until cancelled; "fail" fails; others succeed at once.
    private func queue(_ history: HistoryStore, local: Int = 1) -> JobQueue {
        let queue = JobQueue(limits: [.local: local, .network: 1]) { spec, _ in
            let name = spec.initialTitle
            if name.hasPrefix("hang") { try await Task.sleep(for: .seconds(600)) }
            if name.hasPrefix("fail") { throw ImageConversionError.unreadable(name) }
            return JobOutcome(outputs: [URL(filePath: "/out/\(name).webp")])
        }
        queue.onFinish = history.record
        queue.onChange = { [weak queue] in history.trackUnfinished { queue?.jobs ?? [] } }
        return queue
    }

    @Test func killedJobsComeBackAsInterruptedNeverAsDone() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = HistoryStore(fileURL: file)
        let queue = queue(history)
        let done = queue.enqueue(image("done.png"))
        await queue.finished(done)
        let failed = queue.enqueue(image("fail.png"), followUps: [.convertImage(.init())])
        await queue.finished(failed)
        let stopped = queue.enqueue(image("hang-stopped.png"))
        queue.cancel(stopped)
        let running = queue.enqueue(image("hang.png"), origin: done.id, followUps: [.convertImage(.init(format: .png))])
        let waiting = queue.enqueue(image("waiting.png"))
        history.flushUnfinished()

        // A second start without the first having quit: the process was killed.
        let restored = HistoryStore(fileURL: file)
        restored.restoreUnfinished()
        let byID = Dictionary(uniqueKeysWithValues: restored.entries.map { ($0.id, $0) })

        #expect(restored.entries.count == 5)
        #expect(byID[done.id]?.interruption == nil && byID[done.id]?.failure == nil)
        #expect(byID[failed.id]?.interruption == nil && byID[failed.id]?.followUps?.count == 1)
        #expect(byID[stopped.id]?.interruption == .stopped)
        #expect(byID[running.id]?.interruption == .unfinished)
        #expect(byID[running.id]?.origin == done.id)
        #expect(byID[running.id]?.followUps == [.convertImage(.init(format: .png))])
        #expect(byID[waiting.id]?.interruption == .notStarted)
        #expect(restored.entries.filter { $0.interruption != nil }.allSatisfy { $0.failure != nil && $0.outputs.isEmpty })
        #expect(!FileManager.default.fileExists(atPath: unfinished.path))

        // The same jobs read again are the same entries.
        let again = HistoryStore(fileURL: file)
        again.restoreUnfinished()
        #expect(again.entries == restored.entries)
        queue.cancelAll()
    }

    @Test func quittingRecordsWhatWasRunningAndWaiting() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = HistoryStore(fileURL: file)
        let queue = queue(history)
        let running = queue.enqueue(image("hang.png")), waiting = queue.enqueue(image("later.png"))
        history.freezeUnfinished(queue.jobs)
        await queue.shutdown()
        history.flushUnfinished()

        let restored = HistoryStore(fileURL: file)
        restored.restoreUnfinished()
        #expect(restored.entries.first { $0.id == running.id }?.interruption == .unfinished)
        #expect(restored.entries.first { $0.id == waiting.id }?.interruption == .notStarted)
    }

    @Test func aJobInBothFilesIsTheFinishedOne() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = HistoryStore(fileURL: file)
        let queue = queue(history)
        queue.enqueue(image("hang.png"))
        let job = queue.enqueue(image("done.png"))
        history.flushUnfinished()
        let stale = try Data(contentsOf: unfinished)
        queue.cancel(queue.jobs[0])
        await queue.finished(job)
        try stale.write(to: unfinished)

        let restored = HistoryStore(fileURL: file)
        restored.restoreUnfinished()
        #expect(restored.entries.filter { $0.id == job.id }.map(\.interruption) == [nil])
        #expect(restored.entries.first { $0.id == job.id }?.outputs.isEmpty == false)
    }

    /// Each Retry used to add another entry with the same id: after a restart the job showed up once per attempt.
    @Test func aRetriedJobKeepsOneEntry() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = HistoryStore(fileURL: file)
        let queue = queue(history)
        let job = queue.enqueue(image("fail.png"))
        await queue.finished(job)
        for _ in 0..<3 {
            queue.retry(job)
            await queue.finished(job)
        }
        #expect(history.entries.count { $0.id == job.id } == 1)
        #expect(HistoryStore(fileURL: file).entries.count { $0.id == job.id } == 1)
    }

    @Test func nothingIsLeftWhenEverythingFinished() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = HistoryStore(fileURL: file)
        let queue = queue(history)
        let stopped = queue.enqueue(image("hang.png"))
        queue.cancel(stopped)
        history.flushUnfinished()
        #expect(FileManager.default.fileExists(atPath: unfinished.path))
        queue.remove([stopped.id])
        history.flushUnfinished()
        #expect(!FileManager.default.fileExists(atPath: unfinished.path))
    }

    @Test func interruptedJobsDontPushFinishedOnesOut() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = HistoryStore(fileURL: file, limit: 2)
        let queue = queue(history, local: 4)
        for name in ["a.png", "b.png", "c.png"] { await queue.finished(queue.enqueue(image(name))) }
        for index in 0..<20 { queue.enqueue(image("hang\(index).png")) }
        history.flushUnfinished()
        let restored = HistoryStore(fileURL: file, limit: 2)
        restored.restoreUnfinished()
        #expect(restored.entries.filter { $0.interruption == nil }.map(\.title) == ["c.png", "b.png"])
        #expect(restored.entries.count == 22)
        queue.cancelAll()
    }

    @Test func historyFromOtherVersionsLoads() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let entry = HistoryEntry(id: UUID(), kind: .image, title: "old.png", finishedAt: Date(), outputs: [URL(filePath: "/out/old.webp")], spec: image("old.png"))
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode([entry, entry])) as? [[String: Any]])
        #expect(json[0]["interruption"] == nil && json[0]["followUps"] == nil)
        json[1]["spec"] = ["teleport": [:]]
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        #expect(HistoryStore(fileURL: file).entries == [entry], "one unknown operation doesn't cost the rest")

        try Data("[{".utf8).write(to: file)
        #expect(HistoryStore(fileURL: file).entries.isEmpty)
        #expect(try Data(contentsOf: folder.appending(path: "history.unreadable.json")) == Data("[{".utf8))
    }

    @Test func aMissingSourceIsNamedAsMissing() async throws {
        let spec = JobSpec.convertMedia(MediaConversionRequest(source: URL(filePath: "/nokren-none/clip.mp4"), destinationDirectory: URL(filePath: "/tmp"), options: .init()))
        await #expect { try await JobEngine().run(spec) { _ in } } throws: { ($0 as? SourceUnavailable)?.errorDescription?.contains("/nokren-none") == true }
        let away = JobSpec.transcribe(TranscriptionRequest(source: URL(filePath: "/Volumes/nokren-none/a.m4a"), destinationDirectory: URL(filePath: "/tmp"), options: .init()))
        await #expect { try await JobEngine().run(away) { _ in } } throws: { ($0 as? SourceUnavailable)?.errorDescription?.contains("isn't connected") == true }
    }
}

/// Chains as the app runs them: `JobQueue.continueChain` from `onFinish`, with the specs `NokrenSettings` builds.
@MainActor
struct ChainTests {
    private final class Runs: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        private var failing: Set<String> = []
        func add(_ name: String) { lock.withLock { names.append(name) } }
        var all: [String] { lock.withLock { names.sorted() } }
        func fail(_ name: String, _ fails: Bool) { lock.withLock { _ = fails ? failing.insert(name).inserted : failing.remove(name) != nil } }
        func fails(_ name: String) -> Bool { lock.withLock { failing.contains(name) } }
    }

    private let runs = Runs()

    private func queue() -> JobQueue {
        let runs = runs
        let queue = JobQueue { spec, _ in
            let source = try #require(spec.sourceFile)
            let base = source.deletingPathExtension().lastPathComponent
            runs.add(source.lastPathComponent)
            if runs.fails(source.lastPathComponent) { throw ImageConversionError.unreadable(base) }
            if base.hasPrefix("hang") { try await Task.sleep(for: .seconds(600)) }
            let output: String = switch spec {
            case .convertMedia(let request): request.options.purpose == .extractAudio ? "\(base).m4a" : "\(base).mp4"
            case .convertImage(let request): "\(base)+.\(request.options.format.fileExtension)"
            default: "\(base).txt"
            }
            return JobOutcome(outputs: [URL(filePath: "/out/\(output)")])
        }
        queue.onFinish = { [weak queue] job in _ = queue?.continueChain(after: job) { NokrenSettings().spec(for: $0, file: $1) } }
        return queue
    }

    private var audio: OperationPreset.Step {
        var options = MediaConversionOptions()
        options.purpose = .extractAudio
        return .convertMedia(options)
    }

    private func start(_ steps: [OperationPreset.Step], on name: String, in queue: JobQueue) -> Job {
        queue.enqueue(NokrenSettings().spec(for: steps[0], file: URL(filePath: "/in/\(name)")), followUps: Array(steps.dropFirst()))
    }

    private func settle(_ queue: JobQueue) async { await queue.waitUntilIdle() }

    @Test func retryGoesOnFromTheFailedStepAndLeavesOtherChainsAlone() async {
        let queue = queue()
        runs.fail("talk.m4a", true)
        let first = start([audio, .transcribe(.init())], on: "talk.mp4", in: queue)
        let other = start([audio, .transcribe(.init())], on: "song.mp4", in: queue)
        await settle(queue)

        #expect(runs.all == ["song.m4a", "song.mp4", "talk.m4a", "talk.mp4"])
        let failed = queue.jobs.first { $0.origin == first.id }!
        #expect(queue.jobs.first { $0.origin == other.id }?.state == .succeeded(JobOutcome(outputs: [URL(filePath: "/out/song.txt")])))
        runs.fail("talk.m4a", false)
        queue.retry(failed)
        await settle(queue)
        #expect(runs.all == ["song.m4a", "song.mp4", "talk.m4a", "talk.m4a", "talk.mp4"], "the audio isn't extracted again")
        #expect(failed.state == .succeeded(JobOutcome(outputs: [URL(filePath: "/out/talk.txt")])))
    }

    @Test func stoppingAStepKeepsTheRestForRetry() async {
        let queue = queue()
        let steps: [OperationPreset.Step] = [.convertImage(.init(format: .png)), .convertImage(.init(format: .png, maxPixelSize: 800)), .convertImage(.init(format: .webp))]
        let stopped = start(steps, on: "hang.heic", in: queue)
        let other = start(steps, on: "photo.heic", in: queue)
        while !stopped.state.isRunning { await Task.yield() }
        queue.cancel(stopped)
        await settle(queue)

        #expect(stopped.state == .cancelled)
        #expect(stopped.followUps.count == 2)
        #expect(queue.jobs.count { $0.origin == stopped.id } == 0)
        #expect(other.followUps.isEmpty)
        #expect(queue.jobs.contains { $0.state == .succeeded(JobOutcome(outputs: [URL(filePath: "/out/photo+++.webp")])) })
        // Retried from a relaunch's history entry: a new job with the saved spec and steps.
        let resumed = queue.enqueue(image(of: stopped, named: "again.heic"), origin: stopped.origin, followUps: stopped.followUps)
        await settle(queue)
        #expect(resumed.state.isFinished)
        #expect(queue.jobs.contains { $0.state == .succeeded(JobOutcome(outputs: [URL(filePath: "/out/again+++.webp")])) })
    }

    private func image(of job: Job, named name: String) -> JobSpec {
        guard case .convertImage(var request) = job.spec else { return job.spec }
        request.source = URL(filePath: "/in/\(name)")
        return .convertImage(request)
    }

    @Test func aStepWithNothingToTakeEndsTheChain() async {
        let queue = queue()
        // Not a valid preset (a transcript feeds nothing); a saved one from another version could look like this.
        let job = start([.transcribe(.init()), audio], on: "a.m4a", in: queue)
        await settle(queue)
        #expect(queue.jobs.count == 1)
        #expect(job.followUps.isEmpty)
    }
}
