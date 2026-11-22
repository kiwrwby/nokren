import Foundation

/// What `LinkCleaner` may remove or unwrap. Plain data (Codable) so the same rule set can be exported to
/// other consumers. Parameter patterns are lowercase names; a trailing `*` makes a prefix (`utm_*`).
/// Host patterns match the host and its subdomains (`youtube.com` covers `m.youtube.com`); `google.*`
/// matches the label followed by a country or generic TLD (`google.co.uk`, `google.de`).
public struct LinkRules: Codable, Sendable {
    public struct Site: Codable, Sendable {
        public var name: String
        public var hosts: [String]
        /// Path prefixes the rule applies to; empty means every path.
        public var paths: [String] = []
        public var parameters: [String]
        public var stripsRefPathSegment = false

        func matches(_ link: WebLink) -> Bool {
            hosts.contains { LinkRules.host(link.host, matches: $0) }
                && (paths.isEmpty || paths.contains { link.path.hasPrefix($0) })
        }
    }

    /// A wrapper URL that carries its destination inside itself, so it can be unwrapped offline.
    public struct Redirect: Codable, Sendable {
        public enum Source: Codable, Sendable {
            /// Percent-encoded URL in a query parameter; the first parameter present wins.
            case parameter([String])
            /// Bing's `/ck/a?u=a1<base64url>`.
            case bingBase64(String)
            /// Google AMP viewer: `/amp/s/<host>/<path>` means `https://<host>/<path>`.
            case ampPath
        }

        public var hosts: [String]
        public var path: String
        public var source: Source

        /// `path` is exact, or a prefix when it ends in `*` (and always for the AMP viewer).
        func matches(_ link: WebLink) -> Bool {
            guard hosts.contains(where: { LinkRules.host(link.host, matches: $0) }) else { return false }
            if case .ampPath = source { return link.path.hasPrefix(path) }
            return path.hasSuffix("*") ? link.path.hasPrefix(path.dropLast()) : link.path == path
        }

        func destination(in link: WebLink) -> WebLink? {
            switch source {
            case .parameter(let names):
                // Google sends an empty `q` next to the real `url`; take the first value that is a web link.
                return names.lazy.compactMap { link.value(of: $0).flatMap(WebLink.init) }.first
            case .bingBase64(let name):
                return link.value(of: name).flatMap(Self.decodeBing).flatMap(WebLink.init)
            case .ampPath:
                let rest = link.head.components(separatedBy: path).dropFirst().joined(separator: path)
                guard !rest.isEmpty else { return nil }
                return WebLink("https://" + rest + (link.query.map { "?" + $0.joined(separator: "&") } ?? "") + link.fragment)
            }
        }

        static func decodeBing(_ value: String) -> String? {
            guard value.hasPrefix("a1") else { return nil }
            var base64 = value.dropFirst(2).replacing("-", with: "+").replacing("_", with: "/")
            base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
            return Data(base64Encoded: String(base64)).flatMap { String(data: $0, encoding: .utf8) }
        }
    }

    /// Removed from every link.
    public var tracking: [String]
    public var sites: [Site]
    public var redirects: [Redirect]
    /// Hosts whose links are never changed, and whose redirect wrappers are never unwrapped. A redirect
    /// *to* an excepted host is still unwrapped; only the destination's parameters are kept.
    public var exceptions: [String] = []

    /// Standard rules plus the user's own exceptions and extra parameters.
    public func adding(exceptions: [String], parameters: [String]) -> LinkRules {
        var rules = self
        rules.exceptions += exceptions.compactMap(Self.exceptionHost)
        // A bare "*" would be an empty prefix that matches every parameter.
        rules.tracking += parameters.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty && $0 != "*" }
        return rules
    }

    /// Accepts what people type for a site: `https://www.example.com/path`, `*.example.com`,
    /// `example.com:8080`, `Example.com.` all mean `example.com` (and its subdomains).
    static func exceptionHost(_ entry: String) -> String? {
        var text = entry.trimmingCharacters(in: .whitespaces).lowercased()
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        text = String(text.prefix { $0 != "/" && $0 != "?" && $0 != "#" && $0 != ":" })
        for prefix in ["*.", "www."] where text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
        while text.hasSuffix(".") { text.removeLast() }
        return text.isEmpty ? nil : text
    }

    static func matches(_ name: String, _ patterns: [String]) -> Bool {
        let name = name.lowercased()
        return patterns.contains { $0.hasSuffix("*") ? name.hasPrefix($0.dropLast()) : name == $0 }
    }

    static func host(_ host: String, matches pattern: String) -> Bool {
        if pattern.hasSuffix(".*") {
            let labels = host.split(separator: ".")
            guard let index = labels.lastIndex(of: pattern.dropLast(2)[...]) else { return false }
            // A TLD (`de`, `com`) or a second-level country domain (`co.uk`, `com.br`), nothing else:
            // `google.foo.io` is someone else's site.
            let tail = labels[(index + 1)...]
            switch tail.count {
            case 1: return tail.first!.count <= 3
            case 2: return ["co", "com", "ne", "or", "ac", "go", "gob", "org"].contains(String(tail.first!)) && tail.last!.count == 2
            default: return false
            }
        }
        return host == pattern || host.hasSuffix("." + pattern)
    }

    /// Names that mark a link as signed or carrying credentials. Signed URLs (S3, GCS, CloudFront, Azure
    /// SAS via `sig`, Laravel-style `signature`) cover the whole query, so even removing `utm_source` breaks
    /// them. Names that are tracking somewhere (Bing `sp`, Amazon `sr`) must not appear here.
    static func isSensitive(_ name: String) -> Bool {
        let name = name.lowercased()
        return sensitiveNames.contains(name)
            || sensitivePrefixes.contains { name.hasPrefix($0) }
            || sensitiveSuffixes.contains { name.hasSuffix($0) }
    }

    private static let sensitiveNames: Set<String> = [
        "sig", "signature", "auth", "authkey", "key", "apikey", "api_key", "password", "passwd", "pwd",
        "secret", "session", "sessionid", "session_id", "sid", "ticket", "otp", "nonce", "hmac", "jwt",
        "key-pair-id",
    ]
    private static let sensitivePrefixes = ["x-amz-", "x-goog-", "x-oss-", "oauth_"]
    private static let sensitiveSuffixes = ["token", "signature", "_sig", "secret", "password"]
}

extension LinkRules {
    /// Conservative defaults modelled on Firefox's query-stripping list and ClearURLs, limited to
    /// parameters that only track. Navigation parameters (YouTube `v`, `list`, `t`, `index`; search `q`;
    /// Amazon `th`, `psc`) are never listed.
    public static let standard = LinkRules(
        tracking: [
            "utm_*", "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "gad_source", "msclkid", "yclid",
            "ysclid", "twclid", "ttclid", "li_fat_id", "igshid", "mc_cid", "mc_eid", "_openstat", "_hsenc", "_hsmi",
            "__hssc", "__hstc", "__hsfp", "hsctatracking", "mkt_tok", "oly_anon_id", "oly_enc_id", "vero_id",
            "vero_conv", "rb_clickid", "s_cid", "wickedid", "ml_subscriber", "ml_subscriber_hash", "srsltid",
            "_branch_match_id", "_branch_referrer", "epik", "oft_*",
        ],
        sites: [
            Site(name: "YouTube", hosts: ["youtube.com", "youtu.be", "youtube-nocookie.com"], parameters: ["si", "feature", "pp"]),
            Site(name: "Spotify", hosts: ["open.spotify.com"], parameters: ["si", "nd"]),
            Site(name: "Instagram", hosts: ["instagram.com"], parameters: ["igsh"]),
            Site(name: "X", hosts: ["x.com", "twitter.com"], parameters: ["s", "t", "ref_src", "ref_url"]),
            Site(name: "TikTok", hosts: ["tiktok.com"], parameters: ["_r", "_t", "is_from_webapp", "sender_device", "is_copy_url", "share_app_id", "share_link_id", "social_share_type", "tt_from", "u_code", "timestamp", "user_id", "sec_user_id"]),
            Site(name: "Facebook", hosts: ["facebook.com"], parameters: ["mibextid", "rdid", "__tn__", "__cft__*", "__xts__*", "ref", "fref", "hc_ref"]),
            Site(name: "Reddit", hosts: ["reddit.com"], parameters: ["share_id", "rdt", "ref_source", "ref_campaign"]),
            Site(name: "LinkedIn", hosts: ["linkedin.com"], parameters: ["trk", "trackingid", "lipi", "lici", "refid", "midtoken", "midsig", "trkemail", "original_referer"]),
            Site(name: "Medium", hosts: ["medium.com"], parameters: ["source"]),
            Site(name: "Google Search", hosts: ["google.*"], paths: ["/search", "/webhp"], parameters: [
                "ved", "ei", "sca_esv", "sca_upv", "sxsrf", "oq", "gs_lp", "gs_lcp", "gs_ssp", "gs_l", "aqs", "sourceid",
                "sclient", "uact", "iflsig", "rlz", "bih", "biw", "dpr", "client", "source",
            ]),
            Site(name: "Bing", hosts: ["bing.com"], paths: ["/search", "/images/search", "/videos/search"], parameters: [
                "form", "cvid", "pq", "sc", "qs", "sp", "sk", "ghsh", "ghacc", "ghpl", "lq", "ghc",
            ]),
            Site(name: "Yandex Search", hosts: ["yandex.ru", "yandex.com", "ya.ru"], paths: ["/search"], parameters: ["clid", "redircnt"]),
            Site(name: "Amazon", hosts: ["amazon.*"], parameters: [
                "ref", "ref_", "qid", "sr", "crid", "sprefix", "_encoding", "content-id", "dib", "dib_tag", "pd_rd_*",
                "pf_rd_*", "linkcode", "linkid", "tag", "camp", "creative", "creativeasin", "smid", "spia", "sp_csd",
            ], stripsRefPathSegment: true),
            Site(name: "AliExpress", hosts: ["aliexpress.com", "aliexpress.ru", "aliexpress.us", "taobao.com", "tmall.com", "alibaba.com"], parameters: [
                "spm", "scm", "scm_id", "scm-url", "algo_pvid", "algo_expid", "btsid", "ws_ab_test", "gps-id", "pdp_npi",
                "pdp_ext_f", "aff_platform", "aff_trace_key", "aff_fcid", "aff_fsk", "sk", "terminal_id", "afsmartredirect",
            ]),
            Site(name: "eBay", hosts: ["ebay.*", "ebay.com"], parameters: ["_trkparms", "_trksid", "amdata", "mkcid", "mkrid", "campid", "toolid", "mkevt", "customid"]),
        ],
        redirects: [
            Redirect(hosts: ["google.*"], path: "/url", source: .parameter(["q", "url"])),
            Redirect(hosts: ["google.*"], path: "/amp/s/", source: .ampPath),
            Redirect(hosts: ["l.facebook.com", "lm.facebook.com"], path: "/l.php", source: .parameter(["u"])),
            Redirect(hosts: ["l.instagram.com"], path: "/", source: .parameter(["u"])),
            Redirect(hosts: ["youtube.com"], path: "/redirect", source: .parameter(["q"])),
            Redirect(hosts: ["vk.com", "m.vk.com", "away.vk.com"], path: "/away.php", source: .parameter(["to"])),
            Redirect(hosts: ["steamcommunity.com"], path: "/linkfilter/", source: .parameter(["url", "u"])),
            Redirect(hosts: ["slack-redir.net"], path: "/link", source: .parameter(["url"])),
            Redirect(hosts: ["duckduckgo.com"], path: "/l/", source: .parameter(["uddg"])),
            Redirect(hosts: ["linkedin.com"], path: "/redir/redirect", source: .parameter(["url"])),
            Redirect(hosts: ["out.reddit.com"], path: "/*", source: .parameter(["url"])),
            Redirect(hosts: ["bing.com"], path: "/ck/a", source: .bingBase64("u")),
        ]
    )
}
