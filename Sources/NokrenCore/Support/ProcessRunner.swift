import Darwin
import Foundation

public struct ProcessResult: Sendable {
    public var exitCode: Int32
    public var stderrTail: [String]
}

public enum ProcessRunnerError: Error, LocalizedError {
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .launchFailed(let reason): String(localized: "Could not start the tool: \(reason)")
        }
    }
}

/// Never through a shell. `holding` (`FileLease.standardInput`) becomes the child's standard input, so the lock lasts as
/// long as the child even if this process is killed; the tools Nokren runs read nothing from there.
public enum ProcessRunner {
    public static func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        workingDirectory: URL? = nil,
        holding lock: FileHandle? = nil,
        onStdout: @escaping @Sendable (String) -> Void = { _ in },
        onStderr: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let workingDirectory { process.currentDirectoryURL = workingDirectory }
        let (exitCodes, exitContinuation) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { finished in
            exitContinuation.yield(finished.terminationStatus)
            exitContinuation.finish()
        }
        process.standardInput = lock ?? FileHandle.nullDevice

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        try Task.checkCancellation()
        do {
            try process.run()
        } catch {
            throw ProcessRunnerError.launchFailed(error.localizedDescription)
        }
        let handle = ProcessHandle(process)

        let tail = LineCollector(limit: 40)
        let result: Int32 = await withTaskCancellationHandler {
            async let out: Void = Self.readLines(stdout.fileHandleForReading, onStdout)
            async let err: Void = Self.readLines(stderr.fileHandleForReading) { line in
                tail.append(line)
                onStderr(line)
            }
            _ = await (out, err)
            var code: Int32 = -1
            for await status in exitCodes { code = status }
            return code
        } onCancel: {
            handle.stop()
        }
        try Task.checkCancellation()
        return ProcessResult(exitCode: result, stderrTail: tail.lines)
    }

    /// `FileHandle.bytes` serializes blocking reads across handles: a silent pipe of one job stalls every other
    /// job's output. `readabilityHandler` reads each pipe independently.
    private static func readLines(_ handle: FileHandle, _ onLine: @escaping @Sendable (String) -> Void) async {
        let buffer = LineBuffer(onLine)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            handle.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    buffer.flush()
                    done.resume()
                } else {
                    buffer.append(data)
                }
            }
        }
    }
}

/// Calls arrive serially from one handle's readabilityHandler.
private final class LineBuffer: @unchecked Sendable {
    private var pending = Data()
    private let onLine: @Sendable (String) -> Void

    init(_ onLine: @escaping @Sendable (String) -> Void) { self.onLine = onLine }

    func append(_ data: Data) {
        pending.append(data)
        while let newline = pending.firstIndex(of: 0x0A) {
            emit(pending[pending.startIndex..<newline])
            pending.removeSubrange(pending.startIndex...newline)
        }
    }

    func flush() {
        if !pending.isEmpty { emit(pending) }
        pending.removeAll()
    }

    private func emit(_ bytes: Data) {
        var line = String(decoding: bytes, as: UTF8.self)
        if line.hasSuffix("\r") { line.removeLast() }
        onLine(line)
    }
}

private final class ProcessHandle: @unchecked Sendable {
    private let process: Process

    init(_ process: Process) { self.process = process }

    /// SIGINT first so yt-dlp/ffmpeg can stop their children and close files. If that hangs, SIGKILL the whole
    /// tree: yt-dlp_macos is a PyInstaller bootloader whose Python child (and its ffmpeg) would survive a kill of
    /// the bootloader alone and keep our pipes open forever.
    func stop() {
        guard process.isRunning else { return }
        process.interrupt()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [process] in
            guard process.isRunning else { return }
            for victim in [pid] + Self.descendants(of: pid) { kill(victim, SIGKILL) }
        }
    }

    static func descendants(of pid: pid_t) -> [pid_t] {
        var buffer = [pid_t](repeating: 0, count: 256)
        // Return value is documented inconsistently (count vs bytes); the zeroed buffer makes it irrelevant.
        guard proc_listchildpids(pid, &buffer, Int32(buffer.count * MemoryLayout<pid_t>.size)) > 0 else { return [] }
        let children = buffer.filter { $0 > 0 }
        return children + children.flatMap(descendants(of:))
    }
}
