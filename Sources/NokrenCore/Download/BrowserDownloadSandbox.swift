import Foundation

/// How a browser-initiated yt-dlp run is confined. The URL came from a web page, so neither the
/// page nor anything yt-dlp is sent to on its behalf is trusted:
/// - only site-specific extractors (`--use-extractors default,-generic`): a page that isn't a
///   supported site is refused instead of being scraped for anything that looks like media;
/// - every HTTP(S) request goes through `EgressGuard`, which allows public addresses only;
/// - the process tree runs under a Seatbelt profile (`sandbox-exec`) whose only network
///   permission is the guard's loopback port, so nothing can connect around it (DNS, ffmpeg on
///   rtmp://, a library ignoring the proxy). Writes go only to the job's staging folder and the
///   temporary folder; credentials, browser profiles and mail are unreadable.
///
/// `sandbox-exec` is deprecated by Apple but present and enforced. Without it browser downloads
/// are refused rather than run unconfined.
public enum BrowserDownloadSandbox {
    public static let executable = URL(filePath: "/usr/bin/sandbox-exec")

    public static var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: executable.path) }

    /// Programs that hand work to processes outside the sandbox (LaunchServices, AppleScript, the
    /// keychain): a compromised tool can't use them to step out.
    static let forbiddenPrograms = ["/usr/bin/open", "/usr/bin/osascript", "/usr/bin/security", "/usr/bin/automator", "/usr/bin/shortcuts"]

    /// - Parameters:
    ///   - writable: the only places writes may go (staging, temporary folder); readable too.
    ///   - readable: folders under the home folder the tools need (yt-dlp, ffmpeg, the JavaScript
    ///     runtime when they live there). Nothing else in the home folder can be read.
    public static func profile(proxyPort: UInt16, writable: [URL], readable: [URL] = [], home: URL = URL(filePath: NSHomeDirectory())) -> String {
        func quoted(_ path: String) -> String {
            "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let writableRules = writable.map { "(subpath \(quoted(realPath($0))))" }.joined(separator: " ")
        let readableRules = (readable + writable).map { "(subpath \(quoted(realPath($0))))" }.joined(separator: " ")
        let programs = forbiddenPrograms.map { "(literal \(quoted($0)))" }.joined(separator: " ")
        // Metadata (names, sizes) stays readable so path lookups behave; contents don't.
        return """
        (version 1)
        (allow default)
        (deny network*)
        (allow network-outbound (remote ip "localhost:\(proxyPort)"))
        (deny file-write*)
        (allow file-write* \(writableRules) (literal "/dev/null") (literal "/dev/zero") (literal "/dev/tty") (regex #"^/dev/fd/") (regex #"^/dev/ttys"))
        (deny file-read-data (subpath \(quoted(realPath(home)))) (subpath "/Library/Keychains"))
        (allow file-read-data \(readableRules))
        (deny process-exec \(programs))
        """
    }

    /// Seatbelt matches real paths. `resolvingSymlinksInPath` drops a leading /private, which is
    /// exactly wrong here (/var/folders is /private/var/folders); realpath(3) keeps it. A path that
    /// doesn't exist yet keeps its resolved parent.
    static func realPath(_ url: URL) -> String {
        if let resolved = realpath(url.path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        guard let parent = realpath(url.deletingLastPathComponent().path, nil) else { return url.path }
        defer { free(parent) }
        return String(cString: parent) + "/" + url.lastPathComponent
    }

    /// yt-dlp options for a confined run, placed before the "--" that ends the options.
    public static func restrict(_ arguments: [String]) -> [String] {
        let extra = ["--use-extractors", "default,-generic", "--no-cache-dir"]
        guard let end = arguments.lastIndex(of: "--") else { return arguments + extra }
        return Array(arguments[..<end]) + extra + Array(arguments[end...])
    }

    /// The child environment with the guard as its only proxy, and deno's cache (yt-dlp's
    /// JavaScript runtime) inside a writable folder. The proxy URL, token included, goes in the
    /// environment: other users can read any process's arguments with `ps`, not its environment.
    public static func environment(_ base: [String: String], proxy: String, denoDirectory: URL) -> [String: String] {
        var environment = base.filter { !$0.key.lowercased().hasSuffix("_proxy") }
        for key in ["http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY"] { environment[key] = proxy }
        environment["DENO_DIR"] = denoDirectory.path
        return environment
    }

    /// yt-dlp output with the proxy token removed, for logs that end up in history.
    public static func scrub(_ lines: [String], token: String) -> [String] {
        lines.map { $0.replacingOccurrences(of: token, with: "…") }
    }
}
