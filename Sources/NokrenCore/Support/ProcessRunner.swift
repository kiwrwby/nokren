import Foundation

public struct ProcessResult: Sendable {
    public var exitCode: Int32
    /// Last stderr lines, kept for diagnostics when the tool fails.
    public var stderrTail: [String]
}

public enum ProcessRunnerError: Error, LocalizedError {
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .launchFailed(let reason): "Could not start the tool: \(reason)"
        }
    }
}

/// Runs an executable with an argument array (never through a shell) and streams its output line by line.
public enum ProcessRunner {
    public static func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        workingDirectory: URL? = nil,
        onStdout: @escaping @Sendable (String) -> Void = { _ in },
        onStderr: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let workingDirectory { process.currentDirectoryURL = workingDirectory }
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice

        let (exitCodes, exitContinuation) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { finished in
            exitContinuation.yield(finished.terminationStatus)
            exitContinuation.finish()
        }

        try Task.checkCancellation()
        do {
            try process.run()
        } catch {
            throw ProcessRunnerError.launchFailed(error.localizedDescription)
        }
        let handle = ProcessHandle(process)

        let tail = LineCollector(limit: 40)
        let result: Int32 = try await withTaskCancellationHandler {
            async let out: Void = Self.readLines(stdout.fileHandleForReading, onStdout)
            async let err: Void = Self.readLines(stderr.fileHandleForReading) { line in
                tail.append(line)
                onStderr(line)
            }
            _ = try await (out, err)
            var code: Int32 = -1
            for await status in exitCodes { code = status }
            return code
        } onCancel: {
            handle.stop()
        }
        try Task.checkCancellation()
        return ProcessResult(exitCode: result, stderrTail: tail.lines)
    }

    private static func readLines(_ handle: FileHandle, _ onLine: @Sendable (String) -> Void) async throws {
        for try await line in handle.bytes.lines {
            onLine(line)
        }
    }
}

/// Wraps `Process` so cancellation can signal it from another task.
private final class ProcessHandle: @unchecked Sendable {
    private let process: Process

    init(_ process: Process) { self.process = process }

    /// SIGINT first so yt-dlp/ffmpeg can stop their children and close files; SIGKILL if it hangs.
    func stop() {
        guard process.isRunning else { return }
        process.interrupt()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [process] in
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}
