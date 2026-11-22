import Foundation

/// Result of cleaning one link. Codable: it is the `nokren link clean --json` output and the shape any
/// future consumer (browser extension, MCP tool, Shortcuts) gets.
public struct LinkCleaning: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable {
        /// Tracking parameters were removed or a redirect wrapper was unwrapped.
        case cleaned
        /// A web link with nothing to remove.
        case clean
        /// A web link deliberately left unchanged (signed, authenticated, excepted host); see `warnings`.
        case skipped
        /// Not a single http(s) link.
        case invalid
    }

    public struct Removal: Codable, Sendable, Equatable {
        /// Parameter name as decoded from the query.
        public var name: String
        /// How many times it appeared.
        public var count: Int
        /// Rule that matched: "Tracking" or a site name.
        public var rule: String
    }

    public var original: String
    public var cleaned: String
    public var status: Status
    public var removed: [Removal]
    /// Hosts of redirect wrappers that were peeled off, outermost first.
    public var unwrapped: [String]
    public var warnings: [String]
}

/// Deterministic, offline link cleaner. It only removes parameters a rule names and only unwraps
/// redirect wrappers whose destination is in the URL itself; unknown parameters, fragments and the
/// spelling of everything it keeps (percent-encoding, Unicode, parameter order) stay byte for byte.
/// Links that look signed or authenticated are left alone, because removing anything from them can
/// invalidate the signature or leak into a different meaning.
public struct LinkCleaner: Sendable {
    public var rules: LinkRules

    public init(rules: LinkRules = .standard) {
        self.rules = rules
    }

    private func isExcepted(_ host: String) -> Bool {
        rules.exceptions.contains { LinkRules.host(host, matches: $0) }
    }

    public func clean(_ input: String) -> LinkCleaning {
        let original = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = LinkCleaning(original: original, cleaned: original, status: .invalid, removed: [], unwrapped: [], warnings: [])
        guard var link = WebLink(original) else { return result }

        // Peel redirect wrappers first: the wrapper's own parameters (Google's `usg`, Facebook's `h`) are
        // signatures of the wrapper, not of the destination, and go away with it.
        for _ in 0..<4 {
            guard !isExcepted(link.host), let redirect = rules.redirects.first(where: { $0.matches(link) }),
                  let destination = redirect.destination(in: link) else { break }
            result.unwrapped.append(link.host)
            link = destination
        }

        let site = rules.sites.filter { $0.matches(link) }
        let rule: (String) -> String? = { name in
            if LinkRules.matches(name, rules.tracking) { return "Tracking" }
            return site.first { LinkRules.matches(name, $0.parameters) }?.name
        }
        if let excepted = rules.exceptions.first(where: { LinkRules.host(link.host, matches: $0) }) {
            result.warnings.append("\(excepted) is in the exceptions, so its parameters are kept.")
        } else if link.hasCredentials {
            result.warnings.append("The link contains a user name or password, so it is kept as is.")
        } else if let sensitive = link.parameterNames.first(where: { LinkRules.isSensitive($0) && rule($0) == nil }) ?? link.oauthCallbackName {
            // A name a rule claims as tracking (LinkedIn's `midToken`) isn't a credential, whatever it ends with.
            result.warnings.append("The link carries “\(sensitive)”, which looks like a signature or sign-in token, so it is kept as is.")
        } else {
            result.removed = link.removeParameters(rule: rule)
            if site.contains(where: \.stripsRefPathSegment) { link.stripRefPathSegment() }
        }

        result.cleaned = link.text
        if result.cleaned != original {
            result.status = .cleaned
        } else {
            result.status = result.warnings.isEmpty ? .clean : .skipped
        }
        return result
    }
}

/// A validated http(s) URL kept as the original text, split so only the query (and, for one rule, the
/// path) is ever rewritten.
struct WebLink {
    /// Everything before `?` (or before `#` when there's no query).
    var head: String
    /// Raw query pieces between `&`, without the leading `?`; nil when there's no `?`.
    var query: [Substring]?
    /// Raw fragment including `#`, or "".
    var fragment: String
    let host: String
    let path: String
    let hasCredentials: Bool

    init?(_ text: String) {
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace || $0.isNewline }),
              let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(), !host.isEmpty
        else { return nil }
        self.host = host
        path = components.path
        hasCredentials = components.user != nil || components.password != nil
        let hashIndex = text.firstIndex(of: "#") ?? text.endIndex
        fragment = String(text[hashIndex...])
        let beforeFragment = text[..<hashIndex]
        if let questionIndex = beforeFragment.firstIndex(of: "?") {
            head = String(beforeFragment[..<questionIndex])
            query = beforeFragment[beforeFragment.index(after: questionIndex)...].split(separator: "&", omittingEmptySubsequences: false)
        } else {
            head = String(beforeFragment)
            query = nil
        }
    }

    var text: String {
        guard let query else { return head + fragment }
        return head + "?" + query.joined(separator: "&") + fragment
    }

    /// Decoded parameter names in order, duplicates included.
    var parameterNames: [String] {
        (query ?? []).map(Self.name)
    }

    /// OAuth authorization callbacks carry `code` together with `state`; either alone is ordinary.
    var oauthCallbackName: String? {
        let names = Set(parameterNames.map { $0.lowercased() })
        return names.isSuperset(of: ["code", "state"]) ? "code" : nil
    }

    func value(of name: String) -> String? {
        for piece in query ?? [] where Self.name(piece) == name {
            guard let equals = piece.firstIndex(of: "=") else { return "" }
            let raw = piece[piece.index(after: equals)...]
            return raw.removingPercentEncoding ?? String(raw)
        }
        return nil
    }

    /// Removes every piece whose decoded name `rule(for:)` claims; returns what went, in first-seen order.
    mutating func removeParameters(rule: (String) -> String?) -> [LinkCleaning.Removal] {
        guard let pieces = query else { return [] }
        var removals: [LinkCleaning.Removal] = []
        var kept: [Substring] = []
        for piece in pieces {
            let name = Self.name(piece)
            guard !name.isEmpty, let matched = rule(name) else {
                kept.append(piece)
                continue
            }
            if let index = removals.firstIndex(where: { $0.name == name }) {
                removals[index].count += 1
            } else {
                removals.append(.init(name: name, count: 1, rule: matched))
            }
        }
        guard !removals.isEmpty else { return [] }
        // Empty pieces ("a=1&&b=2") carry nothing; drop them only when the query is being rewritten anyway.
        kept.removeAll(where: \.isEmpty)
        query = kept.isEmpty ? nil : kept
        return removals
    }

    /// Amazon appends tracking as a last path segment: /dp/B0XXXX/ref=sr_1_1.
    mutating func stripRefPathSegment() {
        guard let slash = head.lastIndex(of: "/"), head[head.index(after: slash)...].hasPrefix("ref=") else { return }
        head = String(head[..<slash])
    }

    static func name(_ piece: Substring) -> String {
        let raw = piece.prefix { $0 != "=" }
        return raw.removingPercentEncoding ?? String(raw)
    }
}
