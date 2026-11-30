import Foundation
import Testing
@testable import NokrenCore

/// Runner whose jobs block until released, so tests control timing exactly.
private final class GatedRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var gates: [URL: CheckedContinuation<Void, Never>] = [:]
    /// A job counts as started (and its state as running) before it reaches its gate, so a release can come first.
    private var released: Set<URL> = []
    private(set) var started: [URL] = []

    var run: JobRunner {
        { [self] spec, progress in
            let source: URL = switch spec {
            case .convertImage(let image): image.source
            case .convertMedia(let media): media.source
            case .transcribe(let speech): speech.source
            default: throw CancellationError()
            }
            lock.withLock { started.append(source) }
            progress(JobProgress(fraction: 0.5, title: "working"))
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let early = lock.withLock {
                        guard released.remove(source) == nil else { return true }
                        gates[source] = continuation
                        return false
                    }
                    if early { continuation.resume() }
                }
            } onCancel: { [self] in
                self.release(source)
            }
            try Task.checkCancellation()
            if source.lastPathComponent == "fail" { throw ImageConversionError.unreadable("fail") }
            return JobOutcome(outputs: [source])
        }
    }

    func release(_ url: URL) {
        let gate = lock.withLock {
            let gate = gates.removeValue(forKey: url)
            if gate == nil { released.insert(url) }
            return gate
        }
        gate?.resume()
    }

    var startedCount: Int { lock.withLock { started.count } }
}

@MainActor
struct JobQueueTests {
    func spec(_ name: String) -> JobSpec {
        .convertImage(ImageConversionRequest(source: URL(filePath: "/tmp/\(name)"), destinationDirectory: URL(filePath: "/tmp"), options: .init()))
    }

    func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// A batch of videos and transcriptions held every local slot while waiting for the one encoder or model, so
    /// images and documents dropped after them waited for the whole batch.
    @Test func jobsWaitingForABusyResourceLetOthersPass() async {
        let runner = GatedRunner()
        let queue = JobQueue(limits: [.local: 3, .network: 1], runner: runner.run)
        func video(_ name: String) -> JobSpec {
            var options = MediaConversionOptions()
            options.purpose = .convertVideo
            return .convertMedia(MediaConversionRequest(source: URL(filePath: "/tmp/\(name)"), destinationDirectory: URL(filePath: "/tmp"), options: options))
        }
        func speech(_ name: String) -> JobSpec {
            .transcribe(TranscriptionRequest(source: URL(filePath: "/tmp/\(name)"), destinationDirectory: URL(filePath: "/tmp"), options: .init()))
        }
        let v1 = queue.enqueue(video("v1")), v2 = queue.enqueue(video("v2"))
        let s1 = queue.enqueue(speech("s1")), s2 = queue.enqueue(speech("s2"))
        let image = queue.enqueue(spec("image"))
        await waitFor { runner.startedCount == 3 }
        #expect(v1.state.isRunning && s1.state.isRunning && image.state.isRunning)
        #expect(v2.state == .queued && s2.state == .queued)

        runner.release(URL(filePath: "/tmp/v1"))
        await waitFor { v2.state.isRunning }
        #expect(v2.state.isRunning && s2.state == .queued)
        queue.cancel(s1)
        await waitFor { s2.state.isRunning }
        #expect(s2.state.isRunning)
        for name in ["v2", "s2", "image"] { runner.release(URL(filePath: "/tmp/\(name)")) }
        await queue.waitUntilIdle()
    }

    @Test func respectsLaneLimitAndRunsNextWhenSlotFrees() async {
        let runner = GatedRunner()
        let queue = JobQueue(limits: [.local: 2, .network: 1], runner: runner.run)
        let jobs = ["a", "b", "c"].map { queue.enqueue(spec($0)) }
        await waitFor { runner.startedCount == 2 }
        #expect(runner.startedCount == 2)
        #expect(jobs[2].state == .queued)

        runner.release(URL(filePath: "/tmp/a"))
        await waitFor { jobs[2].state.isRunning }
        #expect(jobs[0].state == .succeeded(JobOutcome(outputs: [URL(filePath: "/tmp/a")])))
        #expect(jobs[0].title == "working", "title from progress is applied")
        #expect(jobs[2].state.isRunning)

        runner.release(URL(filePath: "/tmp/b"))
        runner.release(URL(filePath: "/tmp/c"))
        await queue.waitUntilIdle()
        #expect(!queue.hasActiveJobs)
    }

    /// Shortcuts and Finder wait on their own jobs; a queued job cancelled before it starts must release its waiter too.
    @Test func finishedReturnsForSuccessAndForCancellationBeforeStart() async {
        let runner = GatedRunner()
        let queue = JobQueue(limits: [.local: 1], runner: runner.run)
        let running = queue.enqueue(spec("first"))
        let queued = queue.enqueue(spec("second"))
        await waitFor { runner.startedCount == 1 }
        queue.cancel(queued)
        await queue.finished(queued)
        #expect(queued.state == .cancelled)
        runner.release(URL(filePath: "/tmp/first"))
        await queue.finished(running)
        #expect(running.state == .succeeded(JobOutcome(outputs: [URL(filePath: "/tmp/first")])))
        await queue.finished(running)
    }

    @Test func cancelStopsRunningJobAndRetryRunsItAgain() async {
        let runner = GatedRunner()
        let queue = JobQueue(limits: [.local: 1], runner: runner.run)
        let job = queue.enqueue(spec("x"))
        await waitFor { runner.startedCount == 1 }
        queue.cancel(job)
        #expect(job.state == .cancelled)

        queue.retry(job)
        await waitFor { runner.startedCount == 2 }
        #expect(job.state.isRunning, "stale result of the cancelled attempt must not overwrite the retry")
        runner.release(URL(filePath: "/tmp/x"))
        await waitFor { job.state.isFinished }
        guard case .succeeded = job.state else {
            Issue.record("expected success, got \(job.state)")
            return
        }
    }

    @Test func removeCancelsActiveJobsAndDropsThem() async {
        let runner = GatedRunner()
        let queue = JobQueue(limits: [.local: 1], runner: runner.run)
        let running = queue.enqueue(spec("r"))
        let waiting = queue.enqueue(spec("w"))
        await waitFor { runner.startedCount == 1 }
        queue.remove([running.id, waiting.id])
        #expect(queue.jobs.isEmpty)
        #expect(running.state == .cancelled)
        #expect(runner.startedCount == 1, "a removed queued job must never start")
    }

    @Test func failureCarriesHumanMessageAndReportsOnFinish() async {
        let runner = GatedRunner()
        let queue = JobQueue(limits: [.local: 1], runner: runner.run)
        var finished: [Job.ID] = []
        queue.onFinish = { finished.append($0.id) }
        let job = queue.enqueue(spec("fail"))
        await waitFor { runner.startedCount == 1 }
        runner.release(URL(filePath: "/tmp/fail"))
        await waitFor { job.state.isFinished }
        #expect(job.state == .failed(JobFailure(message: "“fail” isn't an image Nokren can read.", log: [])))
        #expect(finished == [job.id])
    }
}
