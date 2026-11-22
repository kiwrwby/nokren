import Darwin
import Foundation

/// Which URLs the browser may hand to Nokren: public http(s) only. Local files, this Mac and the
/// local network are refused, so a page the user is looking at can't steer Nokren's downloader or
/// fetcher at the router, a dev server or `file:///`.
public enum BridgeURLPolicy {
    /// Syntax and literal-address checks: no network access.
    public static func webURL(_ string: String?) throws(BridgeError) -> URL {
        guard let string, !string.isEmpty, string.utf8.count <= Bridge.maxURLLength,
              let components = URLComponents(string: string), let url = components.url else {
            throw BridgeError(.unsupportedURL, "That isn't a web link.")
        }
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw BridgeError(.unsupportedURL, "Only http and https links can be sent to Nokren.")
        }
        guard components.user == nil, components.password == nil else {
            throw BridgeError(.unsupportedURL, "Links with a user name or password in them aren't accepted.")
        }
        guard let host = components.host?.lowercased(), !host.isEmpty else {
            throw BridgeError(.unsupportedURL, "That link has no host.")
        }
        if isLocalName(host) || isNonPublicAddress(literal: host) {
            throw BridgeError(.unsupportedURL, "Links to this Mac or the local network aren't accepted from the browser.")
        }
        return url
    }

    /// True for an IP literal (v4 or v6, brackets optional) that is routable on the public internet.
    public static func isPublicAddress(_ literal: String) -> Bool {
        let bare = literal.hasPrefix("[") && literal.hasSuffix("]") ? String(literal.dropFirst().dropLast()) : literal
        var v4 = in_addr(), v6 = in6_addr()
        guard inet_pton(AF_INET, bare, &v4) == 1 || inet_pton(AF_INET6, bare, &v6) == 1 else { return false }
        return !isNonPublicAddress(literal: bare)
    }

    /// Every address `host` resolves to, as numeric strings; nil when it doesn't resolve.
    public static func resolve(_ host: String) -> [String]? {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return nil }
        defer { freeaddrinfo(list) }
        var addresses: [String] = []
        var entry: UnsafeMutablePointer<addrinfo>? = first
        while let current = entry {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if let address = current.pointee.ai_addr,
               getnameinfo(address, current.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                addresses.append(String(cString: buffer))
            }
            entry = current.pointee.ai_next
        }
        return addresses
    }

    /// Syntax and literal-address check without throwing: for links and images written into
    /// Markdown, which a previewer may load later.
    public static func isPublicWebURL(_ url: URL) -> Bool {
        (try? webURL(url.absoluteString)) != nil
    }

    /// `checkResolvedHost` on a GCD thread: `getaddrinfo` blocks, and a stalling resolver must not
    /// tie up Swift's cooperative pool.
    public static func checkResolvedHost(of url: URL) async throws(BridgeError) {
        let failure = await withCheckedContinuation { (continuation: CheckedContinuation<BridgeError?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do throws(BridgeError) {
                    try checkResolvedHost(of: url) as Void
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error)
                }
            }
        }
        if let failure { throw failure }
    }

    /// Resolves the host and refuses it when any address is not public. Called right before Nokren
    /// itself connects (a DNS name can point anywhere). A resolver answering differently on the
    /// next lookup (rebinding) is not covered: the fetcher re-checks each redirect, not each socket.
    public static func checkResolvedHost(of url: URL) throws(BridgeError) {
        guard let host = url.host() else { throw BridgeError(.unsupportedURL, "That link has no host.") }
        var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else {
            throw BridgeError(.failed, "\(host) could not be resolved.")
        }
        defer { freeaddrinfo(list) }
        var entry: UnsafeMutablePointer<addrinfo>? = first
        while let current = entry {
            if let address = current.pointee.ai_addr, isNonPublic(address) {
                throw BridgeError(.unsupportedURL, "\(host) points to this Mac or the local network.")
            }
            entry = current.pointee.ai_next
        }
    }

    static func isLocalName(_ host: String) -> Bool {
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        if name == "localhost" || !name.contains(".") && !name.contains(":") && Int(name) == nil { return true }
        return [".localhost", ".local", ".internal", ".lan", ".home.arpa", ".intranet"].contains { name.hasSuffix($0) }
    }

    /// IP literals in any spelling `inet_aton` accepts (`127.1`, `0x7f000001`, `2130706433`) and
    /// bracketed IPv6.
    static func isNonPublicAddress(literal host: String) -> Bool {
        var v4 = in_addr()
        if inet_aton(host, &v4) != 0 { return isNonPublic(v4: UInt32(bigEndian: v4.s_addr)) }
        let bare = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        var v6 = in6_addr()
        if inet_pton(AF_INET6, bare, &v6) == 1 { return isNonPublic(v6: v6) }
        return false
    }

    static func isNonPublic(_ address: UnsafePointer<sockaddr>) -> Bool {
        switch Int32(address.pointee.sa_family) {
        case AF_INET:
            return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { isNonPublic(v4: UInt32(bigEndian: $0.pointee.sin_addr.s_addr)) }
        case AF_INET6:
            return address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { isNonPublic(v6: $0.pointee.sin6_addr) }
        default:
            return true
        }
    }

    static func isNonPublic(v4 address: UInt32) -> Bool {
        let blocked: [(UInt32, UInt32)] = [
            (0x0000_0000, 8), (0x0A00_0000, 8), (0x6440_0000, 10), (0x7F00_0000, 8), (0xA9FE_0000, 16),
            (0xAC10_0000, 12), (0xC000_0000, 24), (0xC0A8_0000, 16), (0xC612_0000, 15), (0xE000_0000, 4), (0xF000_0000, 4),
        ]
        return blocked.contains { network, prefix in
            let mask: UInt32 = prefix == 0 ? 0 : ~UInt32(0) << (32 - prefix)
            return address & mask == network
        }
    }

    static func isNonPublic(v6 address: in6_addr) -> Bool {
        let bytes = withUnsafeBytes(of: address) { Array($0) }
        if bytes.allSatisfy({ $0 == 0 }) { return true }                                    // ::
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }          // ::1
        if bytes[0] & 0xFE == 0xFC { return true }                                          // fc00::/7
        if bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80 { return true }                      // fe80::/10
        if bytes[0] == 0xFF { return true }                                                 // multicast
        if bytes[0..<4] == [0x20, 0x01, 0x00, 0x00] { return true }                         // Teredo 2001::/32
        if bytes[0..<6] == [0x00, 0x64, 0xFF, 0x9B, 0x00, 0x01] { return true }             // local NAT64 64:ff9b:1::/48
        // Forms that carry an IPv4 address: mapped (::ffff:a.b.c.d), compatible (::a.b.c.d),
        // NAT64 (64:ff9b::a.b.c.d) in the last four bytes; 6to4 (2002:aabb:ccdd::) in bytes 2–5.
        let mapped = bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xFF && bytes[11] == 0xFF
        let compatible = bytes[0..<12].allSatisfy { $0 == 0 }
        let nat64 = bytes[0..<4] == [0x00, 0x64, 0xFF, 0x9B] && bytes[4..<12].allSatisfy { $0 == 0 }
        if mapped || compatible || nat64 {
            return isNonPublic(v4: bytes[12..<16].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        }
        if bytes[0] == 0xFE && bytes[1] & 0xC0 == 0xC0 { return true }                      // site-local fec0::/10
        if bytes[0..<8] == [0x01, 0x00, 0, 0, 0, 0, 0, 0] { return true }                  // discard 100::/64
        if bytes[0..<4] == [0x20, 0x01, 0x0D, 0xB8] { return true }                         // documentation 2001:db8::/32
        // SIIT (::ffff:0:a.b.c.d) carries an IPv4 address too.
        if bytes[0..<8].allSatisfy({ $0 == 0 }) && bytes[8] == 0xFF && bytes[9] == 0xFF && bytes[10] == 0 && bytes[11] == 0 {
            return isNonPublic(v4: bytes[12..<16].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        }
        if bytes[0] == 0x20 && bytes[1] == 0x02 {
            return isNonPublic(v4: bytes[2..<6].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        }
        return false
    }
}
