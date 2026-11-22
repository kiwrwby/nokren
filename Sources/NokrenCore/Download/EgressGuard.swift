import Foundation
import Network
import NokrenBridge
import Security

/// The only way out to the network for work the browser asked for (yt-dlp, ffmpeg and the PDF
/// fetcher). A loopback HTTP proxy that
/// - admits a request only with a live per-job token (`Proxy-Authorization: Basic nokren:<token>`),
/// - resolves the destination itself and refuses it when any address is not public,
/// - connects to the address it checked, so a second DNS answer (rebinding) never matters,
/// - re-checks every request: redirects, extractor API calls, CDN segments, embedded players.
///
/// yt-dlp runs under a kernel sandbox that allows network access only to this port
/// (`BrowserDownloadSandbox`), so tools that ignore proxies (ffmpeg on rtmp://, rtsp://) can't
/// go around it.
public final class EgressGuard: @unchecked Sendable {
    public static let shared = EgressGuard()
    public static let user = "nokren"

    public struct Lease: Sendable {
        public let port: UInt16
        public let token: String
        /// For yt-dlp's `--proxy`.
        public var url: String { "http://\(EgressGuard.user):\(token)@127.0.0.1:\(port)" }
    }

    /// Why a destination was refused, for logs and tests.
    public enum Refusal: Equatable, Sendable {
        case unauthorized, malformed, unresolved(String), nonPublic(String), upstream(String)
    }

    private let queue = DispatchQueue(label: "app.nokren.egress-guard")
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var tokens: Set<String> = []
    /// Open client connections: the upstream once connected, whether the client proved a token,
    /// and when bytes last moved (idle tunnels are closed).
    private struct Client {
        var connection: NWConnection
        var upstream: NWConnection?
        var authorized = false
        var lastActivity = Date()
    }
    private var clients: [ObjectIdentifier: Client] = [:]
    private var sweeper: DispatchSourceTimer?
    /// Refusals per token, so a caller can tell its own refused connection from a network error.
    private var refusedTokens: Set<String> = []
    private var starting: [CheckedContinuation<UInt16, Error>] = []
    private let resolve: @Sendable (String) -> [String]?
    private let allows: @Sendable (String) -> Bool
    /// Last refusals, newest last (tests and diagnostics; never shown with tokens).
    private(set) var refusals: [Refusal] = []

    static let maxConnections = 64
    /// Connections that haven't presented a valid token yet: a few silent ones must not crowd out jobs.
    static let maxPending = 16
    /// Marks the guard's own refusals, so callers can tell them from a server's 403.
    public static let refusalHeader = "X-Nokren-Egress"
    static let maxHeadBytes = 16 << 10

    /// `resolve` and `allows` are replaceable for tests only; production uses the system resolver
    /// and `BridgeURLPolicy.isPublicAddress`.
    private let headTimeout: TimeInterval
    private let idleTimeout: TimeInterval

    init(resolve: @escaping @Sendable (String) -> [String]? = BridgeURLPolicy.resolve,
         allows: @escaping @Sendable (String) -> Bool = BridgeURLPolicy.isPublicAddress,
         headTimeout: TimeInterval = 10, idleTimeout: TimeInterval = 120) {
        self.resolve = resolve
        self.allows = allows
        self.headTimeout = headTimeout
        self.idleTimeout = idleTimeout
    }

    /// A token valid until `release`. Starts the listener on first use.
    public func lease() async throws -> Lease {
        let port = try await listeningPort()
        var bytes = [UInt8](repeating: 0, count: 24)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw CocoaError(.featureUnsupported) }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        queue.sync { _ = tokens.insert(token) }
        return Lease(port: port, token: token)
    }

    /// Ends the token: new requests with it are refused. Open tunnels end with their job's process.
    public func release(_ lease: Lease) {
        queue.sync {
            _ = tokens.remove(lease.token)
            _ = refusedTokens.remove(lease.token)
        }
    }

    /// Whether the guard refused a destination for this lease (a CONNECT refusal reaches URLSession
    /// as a connection error, not as a response).
    public func refusedDestination(for lease: Lease) -> Bool {
        queue.sync { refusedTokens.contains(lease.token) }
    }

    func recentRefusals() -> [Refusal] { queue.sync { refusals } }

    private func listeningPort() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                if port != 0 { return continuation.resume(returning: port) }
                starting.append(continuation)
                guard listener == nil else { return }
                do {
                    let parameters = NWParameters.tcp
                    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
                    parameters.acceptLocalOnly = true
                    let listener = try NWListener(using: parameters)
                    listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
                    listener.stateUpdateHandler = { [weak self] state in self?.listenerChanged(state) }
                    self.listener = listener
                    listener.start(queue: queue)
                } catch {
                    finishStarting(.failure(error))
                }
            }
        }
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            port = listener?.port?.rawValue ?? 0
            finishStarting(port != 0 ? .success(port) : .failure(CocoaError(.featureUnsupported)))
        case .failed(let error):
            listener = nil
            port = 0
            finishStarting(.failure(error))
        default:
            break
        }
    }

    private func finishStarting(_ result: Result<UInt16, Error>) {
        let waiting = starting
        starting = []
        waiting.forEach { $0.resume(with: result) }
    }

    // MARK: Connections

    private func accept(_ client: NWConnection) {
        let pending = clients.values.filter { !$0.authorized }.count
        guard clients.count < Self.maxConnections, pending < Self.maxPending else { return client.cancel() }
        let key = ObjectIdentifier(client)
        clients[key] = Client(connection: client)
        client.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                // Closing either end closes the other.
                self?.clients.removeValue(forKey: key)?.upstream?.cancel()
                client.cancel()
            default:
                break
            }
        }
        client.start(queue: queue)
        readHead(client, buffer: Data())
        // A head that doesn't arrive (or never authorizes) in time closes the connection.
        queue.asyncAfter(deadline: .now() + headTimeout) { [weak self] in
            if let entry = self?.clients[key], !entry.authorized { entry.connection.cancel() }
        }
        startSweeper()
    }

    /// Closes tunnels with no traffic for `idleTimeout`; runs only while connections are open.
    private func startSweeper() {
        guard sweeper == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let interval = min(30, idleTimeout / 2)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let cutoff = Date(timeIntervalSinceNow: -self.idleTimeout)
            for entry in self.clients.values where entry.authorized && entry.lastActivity < cutoff { entry.connection.cancel() }
            if self.clients.isEmpty {
                self.sweeper?.cancel()
                self.sweeper = nil
            }
        }
        sweeper = timer
        timer.resume()
    }

    private func touched(_ client: NWConnection) {
        clients[ObjectIdentifier(client)]?.lastActivity = Date()
    }

    private func readHead(_ client: NWConnection, buffer: Data) {
        client.receive(minimumIncompleteLength: 1, maximumLength: Self.maxHeadBytes) { [weak self] data, _, complete, error in
            guard let self else { return client.cancel() }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.route(client, head: buffer[..<end.lowerBound], rest: buffer[end.upperBound...])
            } else if buffer.count > Self.maxHeadBytes || complete || error != nil {
                self.refuse(client, .malformed, status: "400 Bad Request")
            } else {
                self.readHead(client, buffer: buffer)
            }
        }
    }

    private struct Target {
        var host: String
        var port: UInt16
        /// nil for CONNECT; the rewritten request head for plain HTTP.
        var head: Data?
    }

    private func route(_ client: NWConnection, head: Data, rest: Data) {
        guard let text = String(data: head, encoding: .utf8) else { return refuse(client, .malformed, status: "400 Bad Request") }
        let lines = text.components(separatedBy: "\r\n")
        let requestLine = lines[0].split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard requestLine.count == 3 else { return refuse(client, .malformed, status: "400 Bad Request") }
        var headers: [(name: String, value: String)] = []
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return refuse(client, .malformed, status: "400 Bad Request") }
            headers.append((String(line[..<colon]).trimmingCharacters(in: .whitespaces), String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)))
        }
        let authorization = headers.first { $0.name.lowercased() == "proxy-authorization" }?.value ?? ""
        guard let token = token(in: authorization) else {
            return refuse(client, .unauthorized, status: "407 Proxy Authentication Required", extra: "Proxy-Authenticate: Basic realm=\"Nokren\"\r\n")
        }
        clients[ObjectIdentifier(client)]?.authorized = true
        let (method, target, version) = (requestLine[0], requestLine[1], requestLine[2])
        let destination: Target
        if method.uppercased() == "CONNECT" {
            guard let components = URLComponents(string: "https://\(target)"), let host = components.host, let port = components.port,
                  (1...65535).contains(port) else { return refuse(client, .malformed, status: "400 Bad Request") }
            destination = Target(host: host, port: UInt16(port), head: nil)
        } else {
            // Plain http in absolute form. https always tunnels with CONNECT.
            guard let components = URLComponents(string: target), components.scheme?.lowercased() == "http",
                  let host = components.host else { return refuse(client, .malformed, status: "400 Bad Request") }
            let port = components.port ?? 80
            guard (1...65535).contains(port) else { return refuse(client, .malformed, status: "400 Bad Request") }
            var origin = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
            if let query = components.percentEncodedQuery { origin += "?" + query }
            // One request per upstream connection: the next request may name another host and must be
            // checked on its own, so the server is asked to close after this one.
            let dropped: Set<String> = ["proxy-authorization", "proxy-connection", "connection", "keep-alive"]
            var rewritten = "\(method) \(origin) \(version)\r\n"
            for header in headers where !dropped.contains(header.name.lowercased()) { rewritten += "\(header.name): \(header.value)\r\n" }
            rewritten += "Connection: close\r\n\r\n"
            destination = Target(host: host, port: UInt16(port), head: Data(rewritten.utf8) + rest)
        }
        let resolve = resolve, allows = allows
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let host = destination.host.hasPrefix("[") ? String(destination.host.dropFirst().dropLast()) : destination.host
            let addresses = resolve(host)
            self?.queue.async {
                guard let self else { return client.cancel() }
                guard let addresses, !addresses.isEmpty else {
                    return self.refuse(client, .unresolved(host), status: "502 Bad Gateway")
                }
                // Any private answer refuses the name: a mixed answer is how rebinding starts.
                if let blocked = addresses.first(where: { !allows($0) }) {
                    self.refusedTokens.insert(token)
                    return self.refuse(client, .nonPublic(blocked), status: "403 Forbidden")
                }
                self.connect(client, to: addresses[...], destination: destination, rest: rest)
            }
        }
    }

    /// The live token a Basic `Proxy-Authorization` carries, if any.
    private func token(in header: String) -> String? {
        guard header.lowercased().hasPrefix("basic "),
              let decoded = Data(base64Encoded: String(header.dropFirst(6)).trimmingCharacters(in: .whitespaces)),
              let credentials = String(data: decoded, encoding: .utf8),
              let colon = credentials.firstIndex(of: ":"),
              credentials[..<colon] == Self.user else { return nil }
        let token = String(credentials[credentials.index(after: colon)...])
        return tokens.contains(token) ? token : nil
    }

    /// Connects to the checked addresses in order: a dual-stack name whose IPv6 address is
    /// unreachable on this network falls back to IPv4.
    private func connect(_ client: NWConnection, to addresses: ArraySlice<String>, destination: Target, rest: Data) {
        guard let address = addresses.first,
              let host = IPv4Address(address).map(NWEndpoint.Host.ipv4) ?? IPv6Address(address).map(NWEndpoint.Host.ipv6),
              let port = NWEndpoint.Port(rawValue: destination.port) else {
            return refuse(client, .malformed, status: "400 Bad Request")
        }
        let upstream = NWConnection(host: host, port: port, using: .tcp)
        guard clients[ObjectIdentifier(client)] != nil else { return upstream.cancel() }
        clients[ObjectIdentifier(client)]?.upstream = upstream
        // Handlers run on `queue`, one at a time.
        let opened = Box(false)
        upstream.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready where !opened.value:
                opened.value = true
                if let head = destination.head {
                    upstream.send(content: head, completion: .contentProcessed { _ in })
                } else {
                    client.send(content: Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8), completion: .contentProcessed { _ in })
                    if !rest.isEmpty { upstream.send(content: rest, completion: .contentProcessed { _ in }) }
                }
                self.splice(from: client, to: upstream)
                self.splice(from: upstream, to: client)
            case .failed(let error), .waiting(let error):
                upstream.cancel()
                guard !opened.value else { return }
                opened.value = true
                if addresses.count > 1, self.clients[ObjectIdentifier(client)] != nil {
                    self.clients[ObjectIdentifier(client)]?.upstream = nil
                    self.connect(client, to: addresses.dropFirst(), destination: destination, rest: rest)
                } else {
                    self.refuse(client, .upstream(error.localizedDescription), status: "502 Bad Gateway")
                }
            case .cancelled:
                // Only the current upstream takes the client down; one abandoned for the next
                // address doesn't.
                if self.clients[ObjectIdentifier(client)]?.upstream === upstream { client.cancel() }
            default:
                break
            }
        }
        upstream.start(queue: queue)
    }

    private func splice(from source: NWConnection, to sink: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 256 << 10) { [weak self] data, _, complete, error in
            if let data, !data.isEmpty {
                self?.touched(source)
                self?.touched(sink)
                sink.send(content: data, completion: .contentProcessed { [weak self] sendError in
                    if sendError != nil {
                        source.cancel()
                        sink.cancel()
                    } else if complete {
                        sink.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
                    } else if error == nil {
                        self?.splice(from: source, to: sink)
                    }
                })
            } else if complete {
                sink.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
            }
            if error != nil {
                source.cancel()
                sink.cancel()
            }
        }
    }

    private func refuse(_ client: NWConnection, _ refusal: Refusal, status: String, extra: String = "") {
        refusals.append(refusal)
        if refusals.count > 50 { refusals.removeFirst(refusals.count - 50) }
        let body = "Nokren refused this connection.\n"
        let response = "HTTP/1.1 \(status)\r\n\(extra)\(Self.refusalHeader): refused\r\nContent-Type: text/plain\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        client.send(content: Data(response.utf8), isComplete: true, completion: .contentProcessed { _ in client.cancel() })
    }
}

/// Mutable state shared by handlers that all run on one serial queue.
private final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}
