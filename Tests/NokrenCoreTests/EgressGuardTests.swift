import Darwin
import Foundation
import Testing
@testable import NokrenCore

/// A loopback server that records every request head it receives and answers "ok".
final class RecordingServer: @unchecked Sendable {
    let port: UInt16
    private let descriptor: Int32
    private let lock = NSLock()
    private var heads: [String] = []

    init() throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0 }
        }
        guard bound, listen(descriptor, 16) == 0 else { throw POSIXError(.EADDRINUSE) }
        self.descriptor = descriptor
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in serve() }
    }

    var received: [String] { lock.withLock { heads } }

    private func serve() {
        while true {
            let client = accept(descriptor, nil, nil)
            guard client >= 0 else { return }
            var buffer = [UInt8](repeating: 0, count: 16384)
            let count = read(client, &buffer, buffer.count)
            let head = count > 0 ? String(decoding: buffer[..<count], as: UTF8.self) : ""
            lock.withLock { heads.append(head) }
            let reply = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
            _ = reply.withCString { write(client, $0, strlen($0)) }
            close(client)
        }
    }

    func stop() {
        shutdown(descriptor, SHUT_RDWR)
        close(descriptor)
    }
}

@Suite(.serialized)
struct EgressGuardTests {
    /// Sends `request` to the guard and returns everything it answers until it closes.
    func exchange(_ port: UInt16, _ request: String, then extra: String? = nil) -> String {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(descriptor) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = port.bigEndian
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
        guard connected else { return "" }
        _ = request.withCString { write(descriptor, $0, strlen($0)) }
        var answer = ""
        var buffer = [UInt8](repeating: 0, count: 8192)
        var sentExtra = false
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count <= 0 { break }
            answer += String(decoding: buffer[..<count], as: UTF8.self)
            if let extra, !sentExtra, answer.contains("200 Connection Established\r\n\r\n") {
                sentExtra = true
                _ = extra.withCString { write(descriptor, $0, strlen($0)) }
            }
        }
        return answer
    }

    func auth(_ token: String) -> String {
        "Proxy-Authorization: Basic \(Data("nokren:\(token)".utf8).base64EncodedString())\r\n"
    }

    @Test func refusesWithoutAValidToken() async throws {
        let egress = EgressGuard(resolve: { _ in ["93.184.215.14"] })
        let lease = try await egress.lease()
        #expect(exchange(lease.port, "CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n").hasPrefix("HTTP/1.1 407"))
        #expect(exchange(lease.port, "CONNECT example.com:443 HTTP/1.1\r\n\(auth("0000"))\r\n").hasPrefix("HTTP/1.1 407"))
        egress.release(lease)
        #expect(exchange(lease.port, "CONNECT example.com:443 HTTP/1.1\r\n\(auth(lease.token))\r\n").hasPrefix("HTTP/1.1 407"), "a released token is dead")
        #expect(exchange(lease.port, "garbage\r\n\r\n").hasPrefix("HTTP/1.1 400") || exchange(lease.port, "garbage\r\n\r\n").hasPrefix("HTTP/1.1 407"))
    }

    @Test func refusesNonPublicDestinationsWhateverTheName() async throws {
        let answers: [String: [String]] = [
            "rebind.example": ["10.0.0.1"],
            "mixed.example": ["93.184.215.14", "127.0.0.1"],
            "v6.example": ["::ffff:192.168.1.1"],
            "metadata.example": ["169.254.169.254"],
        ]
        let egress = EgressGuard(resolve: { answers[$0] ?? BridgeURLPolicyResolve.literal($0) })
        let lease = try await egress.lease()
        defer { egress.release(lease) }
        for target in ["127.0.0.1:80", "[::1]:443", "rebind.example:443", "mixed.example:443", "v6.example:443", "metadata.example:80"] {
            let answer = exchange(lease.port, "CONNECT \(target) HTTP/1.1\r\n\(auth(lease.token))\r\n")
            #expect(answer.hasPrefix("HTTP/1.1 403") && answer.contains("X-Nokren-Egress: refused"), "\(target): \(answer.prefix(40))")
        }
        let plain = exchange(lease.port, "GET http://rebind.example/admin HTTP/1.1\r\nHost: rebind.example\r\n\(auth(lease.token))\r\n")
        #expect(plain.hasPrefix("HTTP/1.1 403"))
        #expect(egress.recentRefusals().contains(.nonPublic("10.0.0.1")))
        #expect(egress.refusedDestination(for: lease))
    }

    @Test func tunnelsAndRewritesForAllowedDestinations() async throws {
        let server = try RecordingServer()
        defer { server.stop() }
        // Allow loopback here only, to have a destination to splice to.
        let egress = EgressGuard(resolve: { _ in ["127.0.0.1"] }, allows: { _ in true })
        let lease = try await egress.lease()
        defer { egress.release(lease) }

        let tunnel = exchange(lease.port, "CONNECT origin.example:\(server.port) HTTP/1.1\r\n\(auth(lease.token))\r\n",
                              then: "GET /through-tunnel HTTP/1.1\r\nHost: origin.example\r\n\r\n")
        #expect(tunnel.hasPrefix("HTTP/1.1 200 Connection Established") && tunnel.hasSuffix("ok"), "\(tunnel)")

        let plain = exchange(lease.port, "GET http://origin.example:\(server.port)/plain?x=1 HTTP/1.1\r\nHost: origin.example\r\n\(auth(lease.token))Proxy-Connection: keep-alive\r\nConnection: keep-alive\r\n\r\n")
        #expect(plain.hasSuffix("ok"), "\(plain)")
        let forwarded = try #require(server.received.last)
        #expect(forwarded.hasPrefix("GET /plain?x=1 HTTP/1.1\r\n"))
        #expect(!forwarded.lowercased().contains("proxy-authorization") && !forwarded.contains(lease.token))
        #expect(forwarded.contains("Connection: close") && !forwarded.contains("keep-alive"))
        #expect(server.received.contains { $0.hasPrefix("GET /through-tunnel") })
    }

    @Test func fallsBackToTheNextCheckedAddress() async throws {
        let server = try RecordingServer()
        defer { server.stop() }
        // The server listens on IPv4 only, so ::1 refuses and 127.0.0.1 answers.
        let egress = EgressGuard(resolve: { _ in ["::1", "127.0.0.1"] }, allows: { _ in true })
        let lease = try await egress.lease()
        defer { egress.release(lease) }
        let answer = exchange(lease.port, "GET http://dual.example:\(server.port)/x HTTP/1.1\r\nHost: dual.example\r\n\(auth(lease.token))\r\n")
        #expect(answer.hasSuffix("ok"), "\(answer) \(egress.recentRefusals())")
    }

    @Test func silentConnectionsAreDroppedAndCantCrowdOutJobs() async throws {
        let egress = EgressGuard(resolve: { [$0] }, headTimeout: 1)
        let lease = try await egress.lease()
        defer { egress.release(lease) }
        // More silent connections than the pending limit: the extra ones are closed at once, and
        // after the head deadline all of them are.
        var silent: [Int32] = []
        for _ in 0..<(EgressGuard.maxPending + 4) {
            let descriptor = socket(AF_INET, SOCK_STREAM, 0)
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            address.sin_port = lease.port.bigEndian
            _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            silent.append(descriptor)
        }
        defer { silent.forEach { close($0) } }
        try await Task.sleep(for: .milliseconds(1800))
        var buffer = [UInt8](repeating: 0, count: 16)
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        let closed = silent.filter { descriptor in
            setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            return read(descriptor, &buffer, buffer.count) == 0
        }.count
        #expect(closed == silent.count, "\(closed) of \(silent.count) silent connections closed")
        // A job's connection still gets through afterwards.
        #expect(exchange(lease.port, "CONNECT 127.0.0.1:443 HTTP/1.1\r\n\(auth(lease.token))\r\n").hasPrefix("HTTP/1.1 403"))
    }
}

/// Resolver for the tests' literal targets.
enum BridgeURLPolicyResolve {
    static func literal(_ host: String) -> [String]? { [host] }
}
