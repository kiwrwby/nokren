import Dispatch
import Foundation

/// Killed outright, the CLI would leave its ffmpeg or yt-dlp children (their own process tree) and hidden temp
/// files behind; cancelling lets the jobs clean up.
public enum TerminationSignals {
    nonisolated(unsafe) private static var sources: [DispatchSourceSignal] = []

    /// Call once, from the main thread.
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
