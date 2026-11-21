import Foundation
import Testing
@testable import NokrenCore

/// Runner whose jobs block until released, so tests control timing exactly.
private final class GatedRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var gates: [URL: CheckedContinuation<Void, Never>] = [:]
    private(set) var started: [URL] = []

    var run: JobRunner {
        { [self] spec, progress in
            guard case .convertImage(let request) = spec else { throw CancellationError() }
            lock.withLock { started.append(request.source) }
            progress(JobProgress(fraction: 0.5, title: "working"))
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    lock.withLock { gates[request.source] = continuation }
                }
            } onCancel: { [self] in
                self.release(request.source)
            }
            try Task.checkCancellation()
            if request.source.lastPathComponent == "fail" { throw ImageConversionError.unreadable("fail") }
            return JobOutcome(outputs: [request.source])
        }
    }

    func release(_ url: URL) {
        let gate = lock.withLock { gates.removeValue(forKey: url) }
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
