import AppKit
import Darwin
import NokrenBridge

// Native messaging host for the Nokren browser extension. Browsers start it with stdin/stdout as the
// message channel; it relays frames to the app's Unix socket and back, starting the app when needed.
// It has no operations of its own: validation and every action happen in the app.
//
//   nokren-browser-host --install     write host manifests for Firefox and installed Chromium browsers
//   nokren-browser-host --uninstall   remove them

let executable = URL(filePath: CommandLine.arguments[0]).resolvingSymlinksInPath()

switch CommandLine.arguments.dropFirst().first {
case "--install":
    do {
        for file in try BridgeManifests.install(host: executable) { print(file.path) }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
case "--uninstall":
    BridgeManifests.uninstall(host: executable)
    exit(0)
default:
    break
}

signal(SIGPIPE, SIG_IGN)

/// `…/Nokren.app/Contents/Helpers/nokren-browser-host` → `…/Nokren.app`.
func containingApp() -> URL? {
    let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return app.pathExtension == "app" ? app : nil
}

func connectToApp() -> Int32? {
    if let descriptor = BridgeServer.connect(to: BridgeLocation.defaultSocket) { return descriptor }
    guard let app = containingApp() else { return nil }
    // In the background: a link cleaned from the browser shouldn't bring up a window.
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    configuration.addsToRecentItems = false
    configuration.createsNewApplicationInstance = false
    configuration.arguments = ["--background"]
    let launched = DispatchSemaphore(value: 0)
    NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, _ in launched.signal() }
    _ = launched.wait(timeout: .now() + 10)
    for _ in 0..<100 {
        if let descriptor = BridgeServer.connect(to: BridgeLocation.defaultSocket) { return descriptor }
        usleep(100_000)
    }
    return nil
}

let input = STDIN_FILENO
let output = STDOUT_FILENO

guard let socket = connectToApp() else {
    // Answer every request with the reason, then leave when the browser closes the port.
    while let frame = try? BridgeFrame.read(input, limit: Bridge.maxRequestBytes) {
        let id = BridgeRequest.id(in: frame)
        _ = BridgeFrame.write(BridgeReply.failure(id, BridgeError(.appUnavailable, "Nokren isn't running and couldn't be started.")), to: output)
    }
    exit(0)
}

/// Requests sent and replies received, to explain a connection the app closes without answering:
/// that happens when the running Nokren isn't the copy this helper belongs to (its peer check pins
/// its own helper).
final class Relay: @unchecked Sendable {
    private let lock = NSLock()
    private var lastRequest = ""
    private var answered = false
    func sent(_ frame: Data) { lock.withLock { lastRequest = BridgeRequest.id(in: frame) } }
    func received() { lock.withLock { answered = true } }
    /// The unanswered request id, handed out once (both relay threads may hang up).
    func takeUnanswered() -> String? {
        lock.withLock {
            defer { answered = true }
            return answered ? nil : lastRequest
        }
    }
}
let relay = Relay()

/// The app hung up. If it never answered, say why instead of leaving the browser with a dead port.
func hangUp() -> Never {
    if let id = relay.takeUnanswered() {
        let message = "The running Nokren didn't accept this browser helper. Quit other copies of Nokren, or in the one you use open Settings → General → Browser Extension and click Use This Copy."
        _ = BridgeFrame.write(BridgeReply.failure(id, BridgeError(.appUnavailable, message)), to: output)
    }
    exit(0)
}

// App → browser on its own thread; the main thread relays browser → app. Either side closing ends
// the process, which closes the other.
Thread.detachNewThread {
    while true {
        guard let frame = try? BridgeFrame.read(socket, limit: Bridge.maxResponseBytes) else { hangUp() }
        relay.received()
        guard BridgeFrame.write(frame, to: output) else { exit(0) }
    }
}

while true {
    do {
        guard let frame = try BridgeFrame.read(input, limit: Bridge.maxRequestBytes) else { exit(0) }
        relay.sent(frame)
        guard BridgeFrame.write(frame, to: socket) else { hangUp() }
    } catch {
        // The browser's length prefix is past the limit: the stream can't be resynchronised.
        _ = BridgeFrame.write(BridgeReply.failure("", BridgeError(.tooLarge, "The request is too large.")), to: output)
        exit(1)
    }
}
