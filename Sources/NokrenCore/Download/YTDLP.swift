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
        case .ytdlpMissing: String(localized: "yt-dlp is not installed. Install it from Nokren settings or with Homebrew.")
        case .invalidURL: String(localized: "Only http and https links can be downloaded.")
        case .invalidTemplate: String(localized: "The filename template must stay inside the destination folder (no leading “/” or “..”).")
        case .destinationUnavailable(let path): String(localized: "Can't write to \(path).")
        case .failed(let message, _): message
        }
    }

    public var log: [String] {
        if case .failed(_, let log) = self { return log }
        return []
    }
}

/// Pure functions: no I/O here.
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

    /// When no stream is H.264 the best remaining one is downloaded as is; say so instead of leaving a file
    /// QuickTime refuses.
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
        return String(localized: "The site offered no H.264 video at this quality, so the file is \(names.joined(separator: ", ")). QuickTime may not play it; IINA or VLC can.")
    }

    private static func number(_ field: String) -> Double? {
        guard field != "NA", let value = Double(field), value.isFinite else { return nil }
        return value
    }

    public static func humanError(from stderr: [String], fromBrowser: Bool = false) -> String {
        if fromBrowser, stderr.contains(where: { $0.hasPrefix("ERROR:") && $0.lowercased().contains("unsupported url") }) {
            return String(localized: "Links from the browser or an agent are downloaded only from sites yt-dlp supports directly, and this page isn't one.")
        }
        if fromBrowser, stderr.contains(where: { $0.contains("Nokren refused this connection") || $0.lowercased().contains("403 forbidden") && $0.lowercased().contains("proxy") }) {
            return String(localized: "The download tried to reach this Mac or the local network, which isn't allowed for links from the browser or an agent.")
        }
        let errorLine = stderr.last(where: { $0.hasPrefix("ERROR:") })
        guard let errorLine else {
            return stderr.last(where: { !$0.isEmpty }) ?? String(localized: "yt-dlp stopped with an unknown error.")
        }
        let message = errorLine.dropFirst("ERROR:".count).trimmingCharacters(in: .whitespaces)
        let lower = message.lowercased()
        // Ordered: specific causes before generic ones.
        let known: [(String, String)] = [
            ("unsupported url", String(localized: "This site isn't supported by yt-dlp.")),
            ("is not a valid url", String(localized: "This doesn't look like a valid link.")),
            ("drm protected", String(localized: "This content is DRM-protected and can't be downloaded.")),
            ("private video", String(localized: "This video is private.")),
            ("video unavailable", String(localized: "This video is unavailable. It may have been removed or blocked in your region.")),
            ("sign in to confirm", String(localized: "The site wants you to sign in to prove you're not a bot. Try again later.")),
            ("confirm your age", String(localized: "This video is age-restricted and needs a signed-in account.")),
            ("http error 404", String(localized: "Nothing was found at this link (HTTP 404).")),
            ("http error 429", String(localized: "The site is rate-limiting downloads. Wait a bit and retry.")),
            ("http error 403", String(localized: "The site refused the download (HTTP 403). Updating yt-dlp usually fixes this.")),
            ("requested format is not available", String(localized: "The selected quality isn't available for this video. Try “Best Available”.")),
            ("ffmpeg is not installed", String(localized: "This download needs ffmpeg to merge video and audio. Install it with “brew install ffmpeg”.")),
            ("ffmpeg not found", String(localized: "This download needs ffmpeg. Install it with “brew install ffmpeg”.")),
            ("no space left", String(localized: "The disk is full.")),
            ("no such option", String(localized: "Your yt-dlp is too old for Nokren. Update it in settings.")),
            ("nodename nor servname", String(localized: "Couldn't reach the site. Check your connection.")),
            ("timed out", String(localized: "The site didn't respond in time. Check your connection and retry.")),
            ("network is unreachable", String(localized: "You're offline.")),
        ]
        for (needle, human) in known where lower.contains(needle) {
            return human
        }
        return message
    }
}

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

    /// yt-dlp only sees a private staging folder: pointed at the real destination it treats a same-named file as
    /// already downloaded, post-processes it and deletes it.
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
        defer {
            // What stays behind for a retry keeps its lock file.
            if !FileManager.default.fileExists(atPath: staging.path) { unlink(stagingRoot.appending(path: "\(lease.name).lock").path) }
            withExtendedLifetime(lease) {}
        }
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        var stagedRequest = request
        stagedRequest.destination = staging
        var executable = ytdlp
        var arguments = try YTDLP.arguments(for: stagedRequest, toolchain: toolchain)
        var environment = toolchain.childEnvironment
        var egress: EgressGuard.Lease?
        var scratch: TemporaryFolder?
        defer {
            if let egress { EgressGuard.shared.release(egress) }
            scratch?.remove()
        }
        if request.fromBrowser {
            guard BrowserDownloadSandbox.isAvailable else {
                throw DownloadError.failed(message: String(localized: "Downloads from the browser need macOS's sandbox (sandbox-exec), which isn't available."), log: [])
            }
            let lease = try await EgressGuard.shared.lease()
            egress = lease
            let denoFolder = try TemporaryFolder(in: FileManager.default.temporaryDirectory)
            scratch = denoFolder
            let tools = [ytdlp, toolchain.ffmpeg, toolchain.jsRuntime?.url].compactMap { $0?.resolvingSymlinksInPath().deletingLastPathComponent() }
            let profile = BrowserDownloadSandbox.profile(proxyPort: lease.port, writable: [staging, FileManager.default.temporaryDirectory], readable: tools)
            arguments = ["-p", profile, ytdlp.path] + BrowserDownloadSandbox.restrict(arguments)
            environment = BrowserDownloadSandbox.environment(environment, proxy: lease.url, denoDirectory: denoFolder.url.appending(path: "deno"))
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
                holding: lease.childInput,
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
            notes.insert(String(localized: "Some items failed: \(YTDLP.humanError(from: stderrTail, fromBrowser: request.fromBrowser))"), at: 0)
        }
        let bytes = outputs.compactMap(OutputFile.size(of:)).reduce(0, +)
        return JobOutcome(outputs: outputs, outputBytes: outputs.isEmpty ? nil : bytes, notes: notes)
    }

    public static func removeStaleStaging(olderThan age: TimeInterval = 7 * 24 * 3600, in root: URL = Downloader.defaultStagingRoot) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func isStale(_ url: URL) -> Bool {
            guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return false }
            return Date().timeIntervalSince(modified) > age
        }
        for name in Set(folders.map { $0.pathExtension == "lock" ? $0.deletingPathExtension().lastPathComponent : $0.lastPathComponent }) {
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            let lock = root.appending(path: "\(name).lock")
            let exists = FileManager.default.fileExists(atPath: folder.path)
            // The lock's own date says nothing (taking it again doesn't touch the file), so it goes with its folder,
            // and only while nobody holds it.
            guard isStale(exists ? folder : lock), let lease = FileLease.acquire(lock.path) else { continue }
            try? FileManager.default.removeItem(at: folder)
            unlink(lock.path)
            lease.release()
        }
    }

    static func stagingName(for request: DownloadRequest) -> String {
        let key = (try? JSONEncoder().encode(request)) ?? Data(request.url.absoluteString.utf8)
        return SHA256.hash(data: key).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func publish(staging: URL, into destination: URL) throws -> [String: URL] {
        var moved: [String: URL] = [:]
        // Relative subpaths sidestep /var vs /private/var and on-disk case differences of the root.
        let files = try FileManager.default.subpathsOfDirectory(atPath: staging.path).filter { relative in
            let file = staging.appending(path: relative)
            return (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true && !["part", "ytdl"].contains(file.pathExtension)
        }
        for (stem, group) in companions(files) {
            let subfolders = group[0].split(separator: "/").dropLast().map(String.init)
            let directory = subfolders.reduce(destination) { $0.appending(path: $1, directoryHint: .isDirectory) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let urls = group.map { staging.appending(path: $0) }
            let placed = group.count == 1 ? [try OutputFile.place(urls[0], directory: directory)]
                : try OutputFile.placeGroup(urls, stem: stem, directory: directory)
            for (relative, url) in zip(group, placed) { moved[relative] = url }
        }
        return moved
    }

    /// Groups each file with the ones named after it in the same folder ("Clip.mp4" with "Clip.en.vtt" and
    /// "Clip.ru.vtt"), so a name collision renumbers them together. Shorter names claim first; the stem is the
    /// shared name start, the first file's name without its extension.
    static func companions(_ relatives: [String]) -> [(stem: String, files: [String])] {
        var groups: [(stem: String, files: [String])] = []
        var claimed = Set<String>()
        for relative in relatives.sorted(by: { ($0.count, $0) < ($1.count, $1) }) where !claimed.contains(relative) {
            let folder = (relative as NSString).deletingLastPathComponent
            let name = (relative as NSString).lastPathComponent
            let stem = (name as NSString).deletingPathExtension
            let members = [relative] + relatives.filter { other in
                other != relative && !claimed.contains(other) && (other as NSString).deletingLastPathComponent == folder
                    && (other as NSString).lastPathComponent.hasPrefix(stem + ".")
            }.sorted()
            claimed.formUnion(members)
            groups.append((stem, members))
        }
        return groups
    }

    /// yt-dlp echoes the `--paths` we gave it; accept the symlink-resolved spellings too.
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

struct StagingLease: Sendable {
    let name: String
    private let lock: FileLease

    /// For `ProcessRunner.run(holding:)`: a yt-dlp that outlives a killed Nokren keeps its folder to itself.
    var childInput: FileHandle { lock.standardInput }

    static func acquire(_ preferred: String, in root: URL) throws -> StagingLease {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in [preferred, "\(preferred)-\(UUID().uuidString.prefix(8))"] {
            if let lock = FileLease.acquire(root.appending(path: "\(name).lock").path) { return StagingLease(name: name, lock: lock) }
        }
        throw DownloadError.destinationUnavailable(root.path)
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
