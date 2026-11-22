import Darwin
import Foundation
import NokrenCore
import Synchronization

/// The stdio binding: one JSON-RPC message per line on stdin and stdout.
public enum MCPStdio {
    /// Lines longer than this are discarded unread and answered with a parse error.
    static let maxLineBytes = 4 << 20
    /// How long shutdown may take before the process exits anyway (ProcessRunner kills children after 5 s).
    static let shutdownGrace: Duration = .seconds(15)

    /// Serves until stdin closes or SIGINT/SIGTERM arrives, then cancels every request and job, waits for
    /// their processes to stop, and exits.
    @MainActor
    public static func serve(policy: AccessPolicy, modelDownloadLimit: Int64 = NokrenTools.defaultModelDownloadLimit) async -> Never {
        signal(SIGPIPE, SIG_IGN)
        // stdout must carry protocol messages only. Libraries (WhisperKit, PDFKit, ImageIO) and child processes
        // may write to fd 1 or 2, so the protocol gets a private copy of stdout and fd 1 points at /dev/null.
        // stderr gets the same treatment unless NOKREN_DEBUG=1; our own diagnostics use a private copy.
        let protocolFD = fcntl(STDOUT_FILENO, F_DUPFD_CLOEXEC, 3)
        let diagnosticsFD = fcntl(STDERR_FILENO, F_DUPFD_CLOEXEC, 3)
        let null = open("/dev/null", O_WRONLY)
        dup2(null, STDOUT_FILENO)
        if ProcessInfo.processInfo.environment["NOKREN_DEBUG"] != "1" { dup2(null, STDERR_FILENO) }
        close(null)
        let output = LineWriter(descriptor: protocolFD)
        let diagnostics = LineWriter(descriptor: diagnosticsFD)

        let tools = NokrenTools(policy: policy, modelDownloadLimit: modelDownloadLimit)
        let server = MCPServer(handler: tools) { output.write($0) }
        // Paths only: never tool arguments, URLs or file contents.
        diagnostics.write(Data("nokren mcp: serving \(policy.roots.joined(separator: ", "))".utf8))

        let (stop, stopper) = AsyncStream<Int32>.makeStream()
        TerminationSignals.handle { stopper.yield($0) }
        let lines = readLines(STDIN_FILENO)
        let reason = await withTaskGroup(of: String.self) { group in
            group.addTask {
                for await line in lines {
                    if let line { await server.receive(line) } else { await server.rejectOversizedMessage() }
                }
                return "stdin closed"
            }
            group.addTask {
                for await number in stop { return "signal \(number)" }
                return "cancelled"
            }
            let first = await group.next() ?? ""
            group.cancelAll()
            return first
        }

        diagnostics.write(Data("nokren mcp: \(reason); cancelling jobs".utf8))
        let finished = Task { @MainActor in
            await server.cancelAll()
            await tools.shutdown()
            exit(0)
        }
        try? await Task.sleep(for: shutdownGrace)
        finished.cancel()
        diagnostics.write(Data("nokren mcp: shutdown took too long; exiting".utf8))
        exit(1)
    }

    /// Lines from `descriptor` on a thread of their own (a blocking read must not hold up the main actor).
    /// An overlong line arrives as nil, without its bytes.
    static func readLines(_ descriptor: Int32) -> AsyncStream<Data?> {
        let (stream, continuation) = AsyncStream<Data?>.makeStream()
        Thread {
            var buffer = Data()
            var discarding = false
            var chunk = [UInt8](repeating: 0, count: 65_536)
            while true {
                let count = read(descriptor, &chunk, chunk.count)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { break }
                var start = 0
                for index in 0..<count where chunk[index] == UInt8(ascii: "\n") {
                    if discarding {
                        discarding = false
                    } else {
                        buffer.append(contentsOf: chunk[start..<index])
                        if buffer.last == UInt8(ascii: "\r") { buffer.removeLast() }
                        if !buffer.isEmpty { continuation.yield(buffer) }
                    }
                    buffer.removeAll(keepingCapacity: true)
                    start = index + 1
                }
                guard !discarding else { continue }
                buffer.append(contentsOf: chunk[start..<count])
                if buffer.count > maxLineBytes {
                    discarding = true
                    buffer.removeAll()
                    continuation.yield(nil)
                }
            }
            continuation.finish()
        }.start()
        return stream
    }
}

/// Whole lines to a descriptor, one writer at a time, so concurrent responses never interleave.
final class LineWriter: Sendable {
    private let descriptor: Int32
    private let lock = Mutex(())

    init(descriptor: Int32) { self.descriptor = descriptor }

    func write(_ line: Data) {
        var data = line
        data.append(UInt8(ascii: "\n"))
        lock.withLock { _ in
            data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let written = Darwin.write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        return  // The client is gone; shutdown follows when stdin closes.
                    }
                    offset += written
                }
            }
        }
    }
}
