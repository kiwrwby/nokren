import Darwin
import Foundation
import Security

/// Native messaging framing, used unchanged on the app socket: a 32-bit length in native byte order,
/// then that many bytes of UTF-8 JSON.
public enum BridgeFrame {
    public enum ReadError: Error, Equatable {
        /// The peer announced more than `limit`; the stream can't be trusted past this point.
        case tooLarge(Int)
        case truncated
    }

    /// nil at a clean end of stream.
    public static func read(_ descriptor: Int32, limit: Int) throws -> Data? {
        var header = [UInt8](repeating: 0, count: 4)
        switch try readFully(descriptor, into: &header) {
        case 0: return nil
        case 4: break
        default: throw ReadError.truncated
        }
        let length = Int(header.withUnsafeBytes { $0.load(as: UInt32.self) })
        guard length <= limit else { throw ReadError.tooLarge(length) }
        var body = [UInt8](repeating: 0, count: length)
        if length > 0, try readFully(descriptor, into: &body) != length { throw ReadError.truncated }
        return Data(body)
    }

    public static func write(_ data: Data, to descriptor: Int32) -> Bool {
        var length = UInt32(data.count)
        let header = withUnsafeBytes(of: &length) { Data($0) }
        return writeFully(descriptor, header + data)
    }

    /// Bytes read before end of stream; throws nothing for EOF, only for real read errors.
    private static func readFully(_ descriptor: Int32, into buffer: inout [UInt8]) throws -> Int {
        var done = 0
        let total = buffer.count
        while done < total {
            let offset = done
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress! + offset, total - offset) }
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw ReadError.truncated
            }
            done += count
        }
        return done
    }

    private static func writeFully(_ descriptor: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { buffer in
            var done = 0
            while done < buffer.count {
                let count = Darwin.write(descriptor, buffer.baseAddress! + done, buffer.count - done)
                if count < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                done += count
            }
            return true
        }
    }
}

/// Where the app listens. A Unix socket in a per-user 0700 folder: nothing on the network, nothing
/// other users can reach.
public enum BridgeLocation {
    public static var defaultSocket: URL {
        URL.applicationSupportDirectory.appending(path: "Nokren/Bridge/bridge.sock")
    }
}

/// The connecting process, as the kernel reports it.
public struct BridgePeer: Sendable {
    public let uid: uid_t
    public let pid: pid_t
    let auditToken: Data

    /// Checks the peer's running code (not its path on disk) against a code requirement.
    public func satisfies(_ requirement: BridgeCodeRequirement) -> Bool {
        var code: SecCode?
        let attributes = [kSecGuestAttributeAudit: auditToken] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], requirement.requirement) == errSecSuccess
    }

    static func of(_ descriptor: Int32) -> BridgePeer? {
        var credentials = xucred()
        var length = socklen_t(MemoryLayout<xucred>.size)
        guard getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERCRED, &credentials, &length) == 0 else { return nil }
        var pid: pid_t = 0
        length = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0 else { return nil }
        var token = audit_token_t()
        length = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0 else { return nil }
        return BridgePeer(uid: credentials.cr_uid, pid: pid, auditToken: withUnsafeBytes(of: &token) { Data($0) })
    }
}

/// A compiled code requirement. SecRequirement is immutable once created, so sharing it across
/// the accept thread and the app is safe.
public struct BridgeCodeRequirement: @unchecked Sendable {
    public let requirement: SecRequirement

    public init?(_ text: String) {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return nil }
        self.requirement = requirement
    }
}

/// Requirement the native host must satisfy to talk to the app.
public enum BridgeHostRequirement {
    /// With a team identity: that team's signature on the host's identifier. Without one (ad-hoc
    /// development builds) the exact code directory hash of the host shipped inside this app.
    public static func forHost(at executable: URL, identifier: String, teamIdentifier: String?) -> BridgeCodeRequirement? {
        let text: String
        if let teamIdentifier {
            text = "anchor apple generic and certificate leaf[subject.OU] = \"\(teamIdentifier)\" and identifier \"\(identifier)\""
        } else {
            var staticCode: SecStaticCode?
            var information: CFDictionary?
            guard SecStaticCodeCreateWithPath(executable as CFURL, [], &staticCode) == errSecSuccess, let staticCode,
                  SecStaticCodeCheckValidity(staticCode, [], nil) == errSecSuccess,
                  SecCodeCopySigningInformation(staticCode, [], &information) == errSecSuccess,
                  let cdhash = (information as? [String: Any])?[kSecCodeInfoUnique as String] as? Data else { return nil }
            text = "cdhash H\"\(cdhash.map { String(format: "%02x", $0) }.joined())\""
        }
        return BridgeCodeRequirement(text)
    }

    /// The team identifier this process is signed with; nil for ad-hoc signatures.
    public static func ownTeamIdentifier() -> String? {
        var code: SecCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess else { return nil }
        return (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
}

/// One accepted client. Replies and events are written under a lock: events come from the app's
/// job observers while a reply may be on its way.
public final class BridgeConnection: @unchecked Sendable {
    public let peer: BridgePeer
    private let descriptor: Int32
    private let lock = NSLock()
    private var closed = false

    init(descriptor: Int32, peer: BridgePeer) {
        self.descriptor = descriptor
        self.peer = peer
    }

    /// Drops messages over the browser's 1 MB limit rather than sending something the browser
    /// would kill the port for.
    @discardableResult
    public func send(_ data: Data) -> Bool {
        guard data.count <= Bridge.maxResponseBytes else { return false }
        return lock.withLock { !closed && BridgeFrame.write(data, to: descriptor) }
    }

    public var isClosed: Bool { lock.withLock { closed } }

    func close() {
        lock.withLock {
            guard !closed else { return }
            closed = true
            Darwin.shutdown(descriptor, SHUT_RDWR)
            Darwin.close(descriptor)
        }
    }

    func readRequest() throws -> Data? {
        try BridgeFrame.read(descriptor, limit: Bridge.maxRequestBytes)
    }
}

/// Answers requests. Called off the main thread, one request at a time per connection.
public protocol BridgeHandler: AnyObject, Sendable {
    func handle(_ request: BridgeRequest, from connection: BridgeConnection) async -> Result<BridgeResult, BridgeError>
    func connectionClosed(_ connection: BridgeConnection)
}

/// The app's end of the bridge: accepts local connections, drops any peer `authorize` refuses,
/// validates every request and hands it to the handler.
public final class BridgeServer: @unchecked Sendable {
    public enum StartError: Error, Equatable {
        case unsafeFolder(String)
        case alreadyRunning
        case socket(Int32)
    }

    public static let maxConnections = 8

    private let socketURL: URL
    private let authorize: @Sendable (BridgePeer) -> Bool
    private weak var handler: (any BridgeHandler)?
    private var listener: Int32 = -1
    private let lock = NSLock()
    private var connections = 0

    public init(socketURL: URL = BridgeLocation.defaultSocket, authorize: @escaping @Sendable (BridgePeer) -> Bool, handler: any BridgeHandler) {
        self.socketURL = socketURL
        self.authorize = authorize
        self.handler = handler
    }

    public func start() throws(StartError) {
        let folder = socketURL.deletingLastPathComponent()
        try Self.prepare(folder)
        let path = socketURL.path
        if Self.connect(to: socketURL) != nil { throw .alreadyRunning }
        // Only a stale socket of ours is removed; prepare() made sure the folder is ours alone.
        unlink(path)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw .socket(errno) }
        var address = sockaddr_un()
        guard Self.fill(&address, path: path) else {
            Darwin.close(descriptor)
            throw .socket(ENAMETOOLONG)
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(descriptor, 16) == 0 else {
            let failure = errno
            Darwin.close(descriptor)
            throw .socket(failure)
        }
        listener = descriptor
        Thread.detachNewThread { [self] in acceptLoop(descriptor) }
    }

    public func stop() {
        let descriptor = lock.withLock { () -> Int32 in
            let current = listener
            listener = -1
            return current
        }
        guard descriptor >= 0 else { return }
        Darwin.shutdown(descriptor, SHUT_RDWR)
        Darwin.close(descriptor)
        unlink(socketURL.path)
    }

    /// The folder must be a real directory owned by this user and closed to everyone else.
    static func prepare(_ folder: URL) throws(StartError) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
            throw .unsafeFolder(folder.path)
        }
        if info.st_mode & 0o077 != 0, chmod(folder.path, 0o700) != 0 { throw .unsafeFolder(folder.path) }
    }

    static func fill(_ address: inout sockaddr_un, path: String) -> Bool {
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { return false }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        return true
    }

    /// A connected descriptor, or nil when nobody listens. Writes after the app hangs up fail with
    /// EPIPE instead of killing the process.
    public static func connect(to socketURL: URL) -> Int32? {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        var noSigPipe: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        guard fill(&address, path: socketURL.path) else {
            Darwin.close(descriptor)
            return nil
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else {
            Darwin.close(descriptor)
            return nil
        }
        return descriptor
    }

    private func acceptLoop(_ descriptor: Int32) {
        while true {
            let client = accept(descriptor, nil, nil)
            if client < 0 {
                if errno == EINTR || errno == ECONNABORTED { continue }
                return
            }
            var noSigPipe: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            guard let peer = BridgePeer.of(client), peer.uid == getuid(), authorize(peer) else {
                Darwin.close(client)
                continue
            }
            let admitted = lock.withLock { () -> Bool in
                guard connections < Self.maxConnections else { return false }
                connections += 1
                return true
            }
            guard admitted else {
                Darwin.close(client)
                continue
            }
            let connection = BridgeConnection(descriptor: client, peer: peer)
            Thread.detachNewThread { [self] in serve(connection) }
        }
    }

    private func serve(_ connection: BridgeConnection) {
        defer {
            connection.close()
            handler?.connectionClosed(connection)
            lock.withLock { connections -= 1 }
        }
        while true {
            let data: Data
            do {
                guard let frame = try connection.readRequest() else { return }
                data = frame
            } catch {
                // A frame over the limit or cut short: the stream position is lost, so the
                // connection ends after saying why.
                connection.send(BridgeReply.failure("", BridgeError(.tooLarge, "The request is too large or incomplete.")))
                return
            }
            let reply: Data
            do {
                let request = try BridgeRequest.decode(data)
                guard let handler else { return }
                let result = Self.wait { await handler.handle(request, from: connection) }
                switch result {
                case .success(let value): reply = BridgeReply.success(request.id, value)
                case .failure(let error): reply = BridgeReply.failure(request.id, error)
                }
            } catch {
                reply = BridgeReply.failure(BridgeRequest.id(in: data), error)
            }
            guard connection.send(reply) else { return }
        }
    }

    /// Bridges the async handler onto this connection's thread: requests on one connection are
    /// answered in order.
    private static func wait<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var value: T?
        Task {
            value = await work()
            semaphore.signal()
        }
        semaphore.wait()
        return value!
    }
}
