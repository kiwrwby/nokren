import CryptoKit
import Foundation

public enum DownloadError: Error, LocalizedError, DiagnosticError, Equatable {
    case ytdlpMissing
    case invalidURL
    case invalidTemplate
    case destinationUnavailable(String)
    case failed(message: String, log: [String])

    public var errorDescription: String? {
        switch self {
        case .ytdlpMissing: "yt-dlp is not installed. Install it from Nokren settings or with Homebrew."
        case .invalidURL: "Only http and https links can be downloaded."
        case .invalidTemplate: "The filename template must stay inside the destination folder (no leading “/” or “..”)."
        case .destinationUnavailable(let path): "Can't write to \(path)."
        case .failed(let message, _): message
        }
    }

    public var log: [String] {
        if case .failed(_, let log) = self { return log }
        return []
    }
}

/// Builds yt-dlp invocations and interprets their output. Pure functions: no I/O here.
public enum YTDLP {
    static let progressPrefix = "NOKREN_PROGRESS "
    static let itemPrefix = "NOKREN_ITEM "
    static let filePrefix = "NOKREN_FILE "
    static let codecPrefix = "NOKREN_CODEC "

    public static func arguments(for request: DownloadRequest, toolchain: Toolchain) throws -> [String] {
        guard let scheme = request.url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw DownloadError.invalidURL
        }
        let template = request.options.filenameTemplate
        guard !template.isEmpty, !template.hasPrefix("/"), !template.hasPrefix("~"),
              !template.split(separator: "/").contains("..")
        else { throw DownloadError.invalidTemplate }

        var args = [
            // User config files and plugins could change output format or paths and break parsing.
            "--ignore-config", "--no-plugin-dirs",
            "--newline", "--progress", "--color", "never",
            "--progress-delta", "0.25",
            "--progress-template",
            "download:\(progressPrefix)%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress.speed)s|%(progress.eta)s|%(progress.fragment_index)s|%(progress.fragment_count)s|%(progress.status)s",
            "--print", "before_dl:\(itemPrefix)%(format_id)s|%(playlist_index)s|%(n_entries)s|%(title)s",
            "--print", "before_dl:\(codecPrefix)%(vcodec)s",
            "--print", "after_move:\(filePrefix)%(filepath)s",
            "--paths", request.destination.path,
            "--output", template,
            request.options.allowPlaylist ? "--yes-playlist" : "--no-playlist",
        ]
        if let ffmpeg = toolchain.ffmpeg {
            args += ["--ffmpeg-location", ffmpeg.path]
        }
        if let js = toolchain.jsRuntime {
            args += ["--js-runtimes", "\(js.name):\(js.url.path)"]
        }

        let options = request.options
        switch options.mode {
        case .video:
            var sort: [String] = []
            if let height = options.maxHeight { sort.append("res:\(height)") }
            if options.preferCompatible { sort += ["vcodec:h264", "acodec:aac"] }
            if !sort.isEmpty { args += ["--format-sort", sort.joined(separator: ",")] }
            if options.preferCompatible { args += ["--merge-output-format", "mp4"] }
        case .audio:
            args += ["--format", "bestaudio/best", "--extract-audio"]
            if options.audioFormat != .original {
                args += ["--audio-format", options.audioFormat.rawValue, "--audio-quality", "0"]
            }
        }
        if let maxItems = options.maxItems { args += ["--playlist-items", "1:\(maxItems)"] }
        if options.subtitles {
            args += ["--write-subs", "--sub-langs", options.subtitleLanguages]
        }
        // "--" so a URL can never be parsed as an option.
        args += ["--", request.url.absoluteString]
        return args
    }

    public enum Event: Equatable, Sendable {
        case item(title: String, streams: Int, index: Int?, count: Int?)
        case progress(done: Int64?, total: Int64?, speed: Double?, eta: Int?, finished: Bool)
        case file(URL)
        case videoCodec(String)
    }

    public static func parse(_ line: String) -> Event? {
        if line.hasPrefix(progressPrefix) {
            let fields = line.dropFirst(progressPrefix.count).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 8 else { return nil }
            let done = number(fields[0]).map { Int64($0) }
            var total = (number(fields[1]) ?? number(fields[2])).map { Int64($0) }
            // HLS/DASH fragment downloads often have no byte total; fall back to fragment counts.
            var doneBytes = done
            if total == nil, let index = number(fields[5]), let count = number(fields[6]), count > 0 {
                doneBytes = Int64(index)
                total = Int64(count)
            }
            return .progress(done: doneBytes, total: total, speed: number(fields[3]), eta: number(fields[4]).map { Int($0) }, finished: fields[7] == "finished")
        }
        if line.hasPrefix(itemPrefix) {
            let fields = line.dropFirst(itemPrefix.count).split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 4 else { return nil }
            let streams = max(1, fields[0].split(separator: "+").count)
            return .item(title: fields[3], streams: streams, index: number(fields[1]).map { Int($0) }, count: number(fields[2]).map { Int($0) })
        }
        if line.hasPrefix(codecPrefix) {
            return .videoCodec(String(line.dropFirst(codecPrefix.count)))
        }
        if line.hasPrefix(filePrefix) {
            let path = String(line.dropFirst(filePrefix.count))
            return path.hasPrefix("/") ? .file(URL(filePath: path)) : nil
        }
        return nil
    }

    /// Prefer MP4 only sorts the site's formats. When none is H.264 (YouTube above 1080p, sites that serve only VP9 or
    /// AV1), the best remaining stream is downloaded as it is; say so instead of leaving a file QuickTime refuses.
    public static func compatibilityNote(videoCodecs: [String]) -> String? {
        var names: [String] = []
        for codec in videoCodecs {
            let lower = codec.lowercased()
            // NA: the site didn't say; none: audio only.
            guard !["na", "none", ""].contains(lower),
                  !["avc", "h264", "hvc1", "hev1", "h265", "hevc"].contains(where: lower.hasPrefix) else { continue }
            let name = lower.hasPrefix("vp09") || lower.hasPrefix("vp9") ? "VP9" : lower.hasPrefix("av01") ? "AV1" : lower.hasPrefix("vp8") ? "VP8" : codec
            if !names.contains(name) { names.append(name) }
        }
        guard !names.isEmpty else { return nil }
        return "The site offered no H.264 video at this quality, so the file is \(names.joined(separator: ", ")). QuickTime may not play it; IINA or VLC can."
    }

    private static func number(_ field: String) -> Double? {
        guard field != "NA", let value = Double(field), value.isFinite else { return nil }
        return value
    }

    /// Turns yt-dlp's last ERROR line into something a person can act on.
    public static func humanError(from stderr: [String], fromBrowser: Bool = false) -> String {
        // Confined runs (links from the browser or MCP) use only site-specific extractors (see BrowserDownloadSandbox).
        if fromBrowser, stderr.contains(where: { $0.hasPrefix("ERROR:") && $0.lowercased().contains("unsupported url") }) {
            return "Links from the browser or an agent are downloaded only from sites yt-dlp supports directly, and this page isn't one."
        }
        if fromBrowser, stderr.contains(where: { $0.contains("Nokren refused this connection") || $0.lowercased().contains("403 forbidden") && $0.lowercased().contains("proxy") }) {
            return "The download tried to reach this Mac or the local network, which isn't allowed for links from the browser or an agent."
        }
        let errorLine = stderr.last(where: { $0.hasPrefix("ERROR:") })
        guard let errorLine else {
            return stderr.last(where: { !$0.isEmpty }) ?? "yt-dlp stopped with an unknown error."
        }
        let message = errorLine.dropFirst("ERROR:".count).trimmingCharacters(in: .whitespaces)
        let lower = message.lowercased()
        // Ordered: specific causes before generic ones.
        let known: [(String, String)] = [
            ("unsupported url", "This site isn't supported by yt-dlp."),
            ("is not a valid url", "This doesn't look like a valid link."),
            ("drm protected", "This content is DRM-protected and can't be downloaded."),
            ("private video", "This video is private."),
            ("video unavailable", "This video is unavailable. It may have been removed or blocked in your region."),
            ("sign in to confirm", "The site wants you to sign in to prove you're not a bot. Try again later."),
            ("confirm your age", "This video is age-restricted and needs a signed-in account."),
            ("http error 404", "Nothing was found at this link (HTTP 404)."),
            ("http error 429", "The site is rate-limiting downloads. Wait a bit and retry."),
            ("http error 403", "The site refused the download (HTTP 403). Updating yt-dlp usually fixes this."),
            ("requested format is not available", "The selected quality isn't available for this video. Try “Best”."),
            ("ffmpeg is not installed", "This download needs ffmpeg to merge video and audio. Install it with “brew install ffmpeg”."),
            ("ffmpeg not found", "This download needs ffmpeg. Install it with “brew install ffmpeg”."),
            ("no space left", "The disk is full."),
            ("no such option", "Your yt-dlp is too old for Nokren. Update it in settings."),
            ("nodename nor servname", "Couldn't reach the site. Check your connection."),
            ("timed out", "The site didn't respond in time. Check your connection and retry."),
            ("network is unreachable", "You're offline."),
        ]
        for (needle, human) in known where lower.contains(needle) {
            return human
        }
        return message
    }
}

/// Tracks a multi-stream, multi-item yt-dlp run and folds it into one overall fraction.
struct DownloadProgressTracker {
    private(set) var progress = JobProgress(phase: "Starting")
    private var streams = 1
    private var streamIndex = 0
    private(set) var files: [URL] = []
    private(set) var videoCodecs: [String] = []

    mutating func consume(_ event: YTDLP.Event) {
        switch event {
        case .item(let title, let streams, let index, let count):
            self.streams = streams
            streamIndex = 0
            progress.title = title
            progress.itemIndex = index
            progress.itemCount = count
            progress.phase = nil
        case .progress(let done, let total, let speed, let eta, let finished):
            progress.bytesDone = done
            progress.bytesTotal = total
            progress.bytesPerSecond = speed
            progress.secondsRemaining = eta
            let streamFraction = finished ? 1 : (done.flatMap { d in total.map { t in t > 0 ? Double(d) / Double(t) : 0 } } ?? 0)
            let itemFraction = (Double(streamIndex) + min(1, streamFraction)) / Double(streams)
            let index = Double((progress.itemIndex ?? 1) - 1)
            let count = Double(max(1, progress.itemCount ?? 1))
            progress.fraction = min(1, (index + itemFraction) / count)
            progress.phase = nil
            if finished {
                streamIndex += 1
                if streamIndex >= streams { progress.phase = "Processing" }
            }
        case .file(let url):
            files.append(url)
        case .videoCodec(let codec):
            videoCodecs.append(codec)
        }
    }
}

public struct Downloader: Sendable {
    public var toolchain: Toolchain
    public var stagingRoot: URL

    public static var defaultStagingRoot: URL {
        URL.cachesDirectory.appending(path: "Nokren/downloads", directoryHint: .isDirectory)
    }

    public init(toolchain: Toolchain, stagingRoot: URL = Downloader.defaultStagingRoot) {
        self.toolchain = toolchain
        self.stagingRoot = stagingRoot
    }

    /// yt-dlp only ever sees a private staging folder. Pointed at the real destination it treats a same-named
    /// file there as "already downloaded", post-processes it and deletes it (e.g. audio extraction ate an existing video).
    /// Finished files are then moved into the destination without overwriting anything.
    public func run(_ request: DownloadRequest, progress: @escaping @Sendable (JobProgress) -> Void) async throws -> JobOutcome {
        guard let ytdlp = toolchain.ytdlp else { throw DownloadError.ytdlpMissing }
        do {
            try FileManager.default.createDirectory(at: request.destination, withIntermediateDirectories: true)
        } catch {
            throw DownloadError.destinationUnavailable(request.destination.path)
        }
        guard FileManager.default.isWritableFile(atPath: request.destination.path) else {
            throw DownloadError.destinationUnavailable(request.destination.path)
        }

        // Stable per request so a retry after a failure resumes the .part files. If the same request is already
        // running (queued twice, or retried while the cancelled run is still shutting down), use a private folder.
        let lease = try StagingLease.acquire(Self.stagingName(for: request), in: stagingRoot)
        let staging = stagingRoot.appending(path: lease.name, directoryHint: .isDirectory)
        defer { withExtendedLifetime(lease) {} }
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        var stagedRequest = request
        stagedRequest.destination = staging
        var executable = ytdlp
        var arguments = try YTDLP.arguments(for: stagedRequest, toolchain: toolchain)
        var environment = toolchain.childEnvironment
        var egress: EgressGuard.Lease?
        let scratch = FileManager.default.temporaryDirectory.appending(path: "nokren-ytdlp-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer {
            if let egress { EgressGuard.shared.release(egress) }
            try? FileManager.default.removeItem(at: scratch)
        }
        if request.fromBrowser {
            guard BrowserDownloadSandbox.isAvailable else {
                throw DownloadError.failed(message: "Downloads from the browser need macOS's sandbox (sandbox-exec), which isn't available.", log: [])
            }
            let lease = try await EgressGuard.shared.lease()
            egress = lease
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let tools = [ytdlp, toolchain.ffmpeg, toolchain.jsRuntime?.url].compactMap { $0?.resolvingSymlinksInPath().deletingLastPathComponent() }
            let profile = BrowserDownloadSandbox.profile(proxyPort: lease.port, writable: [staging, FileManager.default.temporaryDirectory], readable: tools)
            arguments = ["-p", profile, ytdlp.path] + BrowserDownloadSandbox.restrict(arguments)
            environment = BrowserDownloadSandbox.environment(environment, proxy: lease.url, denoDirectory: scratch.appending(path: "deno"))
            executable = BrowserDownloadSandbox.executable
        }

        let tracker = LockedTracker()
        progress(JobProgress(phase: "Starting"))
        let result: ProcessResult
        do {
            result = try await ProcessRunner.run(
                executable,
                arguments: arguments,
                environment: environment,
                // Our own folder as cwd: never pick up a stray yt-dlp.conf from wherever Nokren was launched.
                workingDirectory: staging,
                onStdout: { line in
                    guard let event = YTDLP.parse(line), let snapshot = tracker.consume(event) else { return }
                    progress(snapshot)
                }
            )
        } catch {
            if error is CancellationError { try? FileManager.default.removeItem(at: staging) }
            throw error
        }
        let stderrTail = egress.map { BrowserDownloadSandbox.scrub(result.stderrTail, token: $0.token) } ?? result.stderrTail
        // A playlist where some items fail still exits non-zero; finished items are real results, deliver them.
        guard result.exitCode == 0 || !tracker.files.isEmpty else {
            // Keep partial files so a retry resumes; drop the folder if there is nothing to resume.
            if (try? FileManager.default.contentsOfDirectory(atPath: staging.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: staging)
            }
            throw DownloadError.failed(message: YTDLP.humanError(from: stderrTail, fromBrowser: request.fromBrowser), log: stderrTail)
        }

        let moved = try Self.publish(staging: staging, into: request.destination)
        // Map before deleting staging: realpath only resolves paths that still exist.
        let outputs = tracker.files.compactMap { Self.relativePath(of: $0, in: staging).flatMap { moved[$0] } }
        try? FileManager.default.removeItem(at: staging)
        var notes = stderrTail
            .filter { $0.hasPrefix("WARNING:") }
            .suffix(3)
            .map { String($0.dropFirst("WARNING:".count)).trimmingCharacters(in: .whitespaces) }
        if request.options.mode == .video, request.options.preferCompatible,
           let note = YTDLP.compatibilityNote(videoCodecs: tracker.videoCodecs) {
            notes.append(note)
        }
        if result.exitCode != 0 {
            notes.insert("Some items failed: \(YTDLP.humanError(from: stderrTail, fromBrowser: request.fromBrowser))", at: 0)
        }
        let bytes = outputs.compactMap(OutputFile.size(of:)).reduce(0, +)
        return JobOutcome(outputs: outputs, outputBytes: outputs.isEmpty ? nil : bytes, notes: notes)
    }

    /// Leftovers of downloads that failed and were never retried. Run at launch, before any download starts.
    public static func removeStaleStaging(olderThan age: TimeInterval = 7 * 24 * 3600, in root: URL = Downloader.defaultStagingRoot) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for folder in folders {
            let modified = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if Date().timeIntervalSince(modified) > age { try? FileManager.default.removeItem(at: folder) }
        }
    }

    static func stagingName(for request: DownloadRequest) -> String {
        let key = (try? JSONEncoder().encode(request)) ?? Data(request.url.absoluteString.utf8)
        return SHA256.hash(data: key).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// Moves every finished file from staging into `destination`, keeping template subfolders.
    /// Returns path relative to staging → final URL.
    static func publish(staging: URL, into destination: URL) throws -> [String: URL] {
        var moved: [String: URL] = [:]
        // Relative subpaths sidestep /var vs /private/var and on-disk case differences of the root.
        for relative in try FileManager.default.subpathsOfDirectory(atPath: staging.path) {
            let file = staging.appending(path: relative)
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  !["part", "ytdl"].contains(file.pathExtension) else { continue }
            let subfolders = relative.split(separator: "/").dropLast().map(String.init)
            let directory = subfolders.reduce(destination) { $0.appending(path: $1, directoryHint: .isDirectory) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            moved[relative] = try OutputFile.place(file, directory: directory)
        }
        return moved
    }

    /// Path of a file yt-dlp reported, relative to staging. yt-dlp echoes the `--paths` we gave it, but accept the
    /// symlink-resolved spellings too.
    static func relativePath(of file: URL, in staging: URL) -> String? {
        var roots = [staging.path, staging.resolvingSymlinksInPath().path, "/private" + staging.path]
        if let resolved = realpath(staging.path, nil) {
            roots.append(String(cString: resolved))
            free(resolved)
        }
        let path = file.path
        for root in roots {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if path.lowercased().hasPrefix(prefix.lowercased()) { return String(path.dropFirst(prefix.count)) }
        }
        return nil
    }
}

/// Exclusive use of a staging folder, held via flock on "<name>.lock" next to it. flock conflicts between
/// separate opens, so it guards against both a second job in this process and the CLI running alongside the app.
final class StagingLease: @unchecked Sendable {
    let name: String
    private let descriptor: Int32

    private init(name: String, descriptor: Int32) {
        self.name = name
        self.descriptor = descriptor
    }

    /// Takes `preferred` if nobody holds it, otherwise a fresh private name (no resume, but no shared files).
    static func acquire(_ preferred: String, in root: URL) throws -> StagingLease {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in [preferred, "\(preferred)-\(UUID().uuidString.prefix(8))"] {
            let fd = open(root.appending(path: "\(name).lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
            guard fd >= 0 else { break }
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return StagingLease(name: name, descriptor: fd) }
            close(fd)
        }
        throw DownloadError.destinationUnavailable(root.path)
    }

    deinit {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}

private final class LockedTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var tracker = DownloadProgressTracker()

    func consume(_ event: YTDLP.Event) -> JobProgress? {
        lock.withLock {
            tracker.consume(event)
            switch event {
            case .file, .videoCodec: return nil
            case .item, .progress: return tracker.progress
            }
        }
    }

    var files: [URL] { lock.withLock { tracker.files } }
    var videoCodecs: [String] { lock.withLock { tracker.videoCodecs } }
}
