import Dispatch
import Foundation

/// SIGINT and SIGTERM as events instead of the default immediate exit. Killed outright, a command-line
/// process leaves its ffmpeg or yt-dlp children running (they are in their own process tree, not
/// signalled with us) and their hidden temp files in the destination. Cancelling the jobs instead
/// lets `ProcessRunner` stop the children and the jobs remove what they wrote.
public enum TerminationSignals {
    nonisolated(unsafe) private static var sources: [DispatchSourceSignal] = []

    /// Calls `handler` with the signal number on every SIGINT or SIGTERM. Call once, from the main thread.
    public static func handle(_ handler: @escaping @Sendable (Int32) -> Void) {
        for number in [SIGINT, SIGTERM] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { handler(number) }
            source.resume()
            sources.append(source)
        }
    }
}
