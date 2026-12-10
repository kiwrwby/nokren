import Foundation
import Observation

public typealias JobRunner = @Sendable (JobSpec, @escaping @Sendable (JobProgress) -> Void) async throws -> JobOutcome

/// Single owner of job state.
@MainActor
@Observable
public final class JobQueue {
    public private(set) var jobs: [Job] = []

    @ObservationIgnored private var tasks: [Job.ID: Task<Void, Never>] = [:]
    /// Cancelled tasks whose processes may still be shutting down; awaited by `shutdown()`.
    @ObservationIgnored private var draining: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let runner: JobRunner
    @ObservationIgnored private let limits: [JobLane: Int]
    /// Not called for cancellation of queued jobs.
    @ObservationIgnored public var onFinish: ((Job) -> Void)?
    /// After any change of which jobs there are or whether they wait, run or have ended; not for progress.
    @ObservationIgnored public var onChange: (() -> Void)?
    @ObservationIgnored private var waiters: [Job.ID: [CheckedContinuation<Void, Never>]] = [:]

    public static let defaultLimits: [JobLane: Int] = [
        .network: 3,
        .local: max(2, ProcessInfo.processInfo.activeProcessorCount / 2),
    ]

    public init(limits: [JobLane: Int] = JobQueue.defaultLimits, runner: @escaping JobRunner = JobEngine().run) {
        self.limits = limits
        self.runner = runner
    }

    @discardableResult
    public func enqueue(_ spec: JobSpec, origin: UUID? = nil, followUps: [OperationPreset.Step] = []) -> Job {
        let job = Job(spec: spec, origin: origin, followUps: followUps)
        jobs.append(job)
        schedule()
        return job
    }

    /// Starts the next step of a preset chain on the outputs of `job` it can take, as jobs of their own; intermediate
    /// files stay where their step wrote them, like any result. Empty when the chain ends here.
    public func continueChain(after job: Job, spec: (OperationPreset.Step, URL) -> JobSpec) -> [Job] {
        guard case .succeeded(let outcome) = job.state, let next = job.followUps.first else { return [] }
        let remaining = Array(job.followUps.dropFirst())
        job.followUps = []
        return outcome.outputs.filter { next.accepts(InputClassifier.kind(of: $0)) }
            .map { enqueue(spec(next, $0), origin: job.id, followUps: remaining) }
    }

    public func cancel(_ job: Job) {
        guard !job.state.isFinished else { return }
        if let task = tasks.removeValue(forKey: job.id) {
            task.cancel()
            let key = UUID()
            draining[key] = task
            Task { [weak self] in
                await task.value
                self?.draining[key] = nil
            }
        }
        job.state = .cancelled
        wake(job.id)
        schedule()
    }

    public func cancelAll() {
        jobs.forEach(cancel)
    }

    public func retry(_ job: Job) {
        switch job.state {
        case .failed, .cancelled:
            job.state = .queued
            schedule()
        default:
            break
        }
    }

    public func remove(_ ids: Set<Job.ID>) {
        for job in jobs where ids.contains(job.id) { cancel(job) }
        jobs.removeAll { ids.contains($0.id) }
        onChange?()
    }

    public func removeFinished() {
        jobs.removeAll { $0.state.isFinished }
        onChange?()
    }

    public func shutdown() async {
        cancelAll()
        for task in Array(draining.values) { await task.value }
    }

    public var hasActiveJobs: Bool { jobs.contains { !$0.state.isFinished } }

    /// Returns once the job has succeeded, failed or been cancelled.
    public func finished(_ job: Job) async {
        guard !job.state.isFinished else { return }
        await withCheckedContinuation { waiters[job.id, default: []].append($0) }
    }

    private func wake(_ id: Job.ID) {
        waiters.removeValue(forKey: id)?.forEach { $0.resume() }
    }

    public func waitUntilIdle() async {
        while hasActiveJobs {
            let pending = Array(tasks.values)
            if pending.isEmpty { return }
            for task in pending { await task.value }
        }
    }

    /// First come, first served, except that a job waiting for a busy resource lets the jobs behind it start.
    private func schedule() {
        var busy = Set(jobs.compactMap { $0.state.isRunning ? $0.spec.resource : nil })
        for lane in JobLane.allCases {
            let limit = limits[lane] ?? 1
            var running = jobs.count { $0.lane == lane && $0.state.isRunning }
            for job in jobs where job.lane == lane && job.state == .queued {
                guard running < limit else { break }
                if let resource = job.spec.resource {
                    guard !busy.contains(resource) else { continue }
                    busy.insert(resource)
                }
                start(job)
                running += 1
            }
        }
        onChange?()
    }

    private func start(_ job: Job) {
        job.attempt += 1
        job.state = .running(JobProgress())
        let attempt = job.attempt
        let id = job.id
        let spec = job.spec
        let runner = runner
        // Newest-only buffer: the UI needs the latest progress, not every tick.
        let (updates, sink) = AsyncStream<JobProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))

        tasks[id] = Task { [weak self] in
            let observer = Task { [weak self] in
                for await progress in updates { self?.apply(progress, to: id, attempt: attempt) }
            }
            let result: Result<JobOutcome, Error>
            do {
                result = .success(try await runner(spec) { sink.yield($0) })
            } catch {
                result = .failure(error)
            }
            sink.finish()
            await observer.value
            self?.finish(id, attempt: attempt, result: result)
        }
    }

    private func current(_ id: Job.ID, attempt: Int) -> Job? {
        guard let job = jobs.first(where: { $0.id == id }), job.attempt == attempt, job.state.isRunning else { return nil }
        return job
    }

    private func apply(_ progress: JobProgress, to id: Job.ID, attempt: Int) {
        guard let job = current(id, attempt: attempt) else { return }
        if let title = progress.title, !title.isEmpty { job.title = title }
        job.state = .running(progress)
    }

    private func finish(_ id: Job.ID, attempt: Int, result: Result<JobOutcome, Error>) {
        guard let job = current(id, attempt: attempt) else { return }
        tasks[id] = nil
        switch result {
        case .success(let outcome):
            job.state = .succeeded(outcome)
        case .failure(let error) where error is CancellationError:
            job.state = .cancelled
        case .failure(let error):
            job.state = .failed(JobFailure(
                message: error.localizedDescription,
                log: (error as? DiagnosticError)?.log ?? []
            ))
        }
        onFinish?(job)
        wake(id)
        schedule()
    }
}
