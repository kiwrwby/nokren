import AppKit
import Foundation
import NokrenCore
import NokrenMCP
import Synchronization

// Output contract for launchers (Raycast, Vorssaint script links): result paths on stdout, one per line;
// progress and errors on stderr; exit code 1 if any job failed.

let usage = """
usage:
  nokren download [--audio] [--audio-format original|m4a|mp3|opus|flac] [--max-height N]
                  [--no-compatible] [--subs] [--playlist] [--to DIR] URL...
  nokren convert  [--format jpeg|png|webp|avif|heic|tiff|gif] [--quality 0-100] [--lossless]
                  [--max-size PX] [--keep-metadata] [--to DIR] FILE...
  nokren audio    [--format m4a|mp3|flac|wav|opus] [--quality KBPS] [--reencode] [--to DIR] FILE...
  nokren video    [--format mp4|mkv|webm|mov] [--codec h264|hevc] [--quality high|balanced|compact]
                  [--max-height N] [--copy] [--to DIR] FILE...
  nokren transcribe [--model auto|tiny|base|base.en|small|small.en|large-v3-turbo|large-v3|NAME] [--language auto|CODE]
                  [--translate] [--vocabulary TEXT] [--format txt,srt,vtt,json] [--json]
                  [--speakers auto|N [--speaker-names NAME,NAME...]]
                  [--download-model [--max-download-mb N]] [--to DIR] FILE...
                  (--speakers labels who speaks when, on this Mac; names go to speakers in the order they first speak)
  nokren models   [--json]  (transcription models and the speaker model: installed, size, download size, policy)
  nokren models download NAME|speakers | --repo OWNER/NAME --folder PATH [--revision REV] [--tokenizer OWNER/NAME] [--max-download-mb N]
  nokren models import FOLDER [--name NAME]   (a WhisperKit Core ML model folder; validated and copied)
  nokren models delete NAME|speakers
  nokren languages [--model NAME] [--json]
  nokren link clean [--json] [--copy] [--except HOST,...] [--strip PARAM,...] [URL...]
                  (no URL: one per line from stdin; exit 1 if any input isn't a web link)
  nokren doc convert  [--preset fast|balanced|agent] [--ocr] [--password P] [--to DIR] [--json] FILE...
  nokren doc inspect  [--password P] [--json] FILE
  nokren doc sections [--password P] [--json] FILE
  nokren doc read     (--chunk ID | --section ID | --pages N[-M]) [--password P] [--json] FILE
  nokren doc cache    (status | clear) [--json]
                  (exit 1: conversion failed, 2: usage, 3: password needed or wrong, 4: no such section/page)
  nokren tools    [install]
  nokren mcp serve [--root DIR]... [--max-model-download-mb N]
                  (MCP server on stdin/stdout for agents; tools may use only the roots, default: the current folder;
                   a call may download a transcription model up to N MB, default 1024)
  nokren --help | --version
"""

/// Cache leases the process holds until it exits: `exit` runs no defers, and a local would be released
/// after its last use.
nonisolated(unsafe) var heldLeases: [DocumentCache.Lease] = []

nonisolated(unsafe) var messages = FileHandle.standardError

func fail(_ message: String) -> Never {
    messages.write(Data((message + "\n").utf8))
    exit(2)
}

func log(_ message: String) {
    messages.write(Data((message + "\n").utf8))
}

/// PDFKit logs through NSLog for every page; our messages go to a copy of stderr and fd 2 points at /dev/null.
func silenceLibraryLogs() {
    let saved = dup(STDERR_FILENO)
    let null = open("/dev/null", O_WRONLY)
    guard saved >= 0, null >= 0 else { return }
    dup2(null, STDERR_FILENO)
    close(null)
    messages = FileHandle(fileDescriptor: saved, closeOnDealloc: false)
}

struct Arguments {
    var flags: Set<String> = []
    var values: [String: String] = [:]
    var positional: [String] = []

    /// An option outside `valued` and `known` is refused: a mistyped `--lossles` must not run with other settings.
    init(_ raw: ArraySlice<String>, valued: Set<String>, known: Set<String> = []) {
        var iterator = raw.makeIterator()
        while let arg = iterator.next() {
            if arg == "--" {
                while let rest = iterator.next() { positional.append(rest) }
            } else if valued.contains(arg) {
                guard let value = iterator.next() else { fail("\(arg) needs a value") }
                values[arg] = value
            } else if arg.hasPrefix("--") {
                guard known.contains(arg) else { fail("unknown option \(arg)\n\(usage)") }
                flags.insert(arg)
            } else {
                positional.append(arg)
            }
        }
    }
}

func folder(_ path: String?) -> URL? {
    path.map { URL(filePath: ($0 as NSString).expandingTildeInPath, directoryHint: .isDirectory) }
}

func describe(_ progress: JobProgress) -> String {
    var parts: [String] = []
    if let fraction = progress.fraction { parts.append(String(format: "%5.1f%%", fraction * 100)) }
    if let phase = progress.phase { parts.append(phase) }
    if let speed = progress.bytesPerSecond, speed > 0 {
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s")
    }
    if let index = progress.itemIndex, let count = progress.itemCount { parts.append("item \(index)/\(count)") }
    return parts.joined(separator: "  ")
}

func run(_ specs: [JobSpec], concurrency: Int, json: Bool = false) async -> Bool {
    let interrupted = Mutex<Int32?>(nil)
    let jobs = Task { await runJobs(specs, concurrency: concurrency, json: json) }
    TerminationSignals.handle { number in
        interrupted.withLock { $0 = $0 ?? number }
        jobs.cancel()
    }
    let ok = await jobs.value
    if let number = interrupted.withLock({ $0 }) { exit(128 + number) }
    return ok
}

/// One result line per job on stdout for `--json`, in the order the jobs finish.
struct JobReport: Encodable {
    var source: String
    var outputs: [String]
    var notes: [String]
    var language: String?
    var languageConfidence: Double?
    var speakers: Int?
}

func runJobs(_ specs: [JobSpec], concurrency: Int, json: Bool = false) async -> Bool {
    let engine = JobEngine()
    let interactive = isatty(STDERR_FILENO) == 1
    return await withTaskGroup(of: Bool.self) { group in
        var pending = specs.makeIterator()
        func addNext() {
            guard let spec = pending.next() else { return }
            group.addTask {
                let name = spec.initialTitle
                do {
                    let outcome = try await engine.run(spec) { progress in
                        if interactive { log("\(progress.title ?? name)  \(describe(progress))") }
                    }
                    if json {
                        let encoder = JSONEncoder()
                        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                        encoder.keyEncodingStrategy = .convertToSnakeCase
                        let report = JobReport(source: name, outputs: outcome.outputs.map(\.path), notes: outcome.notes, language: outcome.language,
                                               languageConfidence: outcome.languageConfidence.map { ($0 * 1000).rounded() / 1000 }, speakers: outcome.speakers)
                        print(String(decoding: (try? encoder.encode(report)) ?? Data("{}".utf8), as: UTF8.self))
                    } else {
                        for output in outcome.outputs { print(output.path) }
                    }
                    // Local-only count behind the app's optional support note (never sent anywhere).
                    SupportUsageStore().recordOperation(UUID())
                    if !json { for note in outcome.notes { log("note: \(name): \(note)") } }
                    if let input = outcome.inputBytes, let output = outcome.outputBytes {
                        log("\(name): \(ByteCountFormatter.string(fromByteCount: input, countStyle: .file)) → \(ByteCountFormatter.string(fromByteCount: output, countStyle: .file))")
                    }
                    return true
                } catch is CancellationError {
                    log("error: \(name): cancelled")
                    return false
                } catch {
                    log("error: \(name): \(error.localizedDescription)")
                    return false
                }
            }
        }
        for _ in 0..<concurrency { addNext() }
        var allSucceeded = true
        for await succeeded in group {
            allSucceeded = allSucceeded && succeeded
            addNext()
        }
        return allSucceeded
    }
}

func downloadLimit(_ args: Arguments) -> Int64? {
    guard let limit = args.values["--max-download-mb"] else { return nil }
    guard let megabytes = Int64(limit), megabytes > 0 else { fail("--max-download-mb must be a positive number") }
    return megabytes * 1_000_000
}

/// A model is no use on a Mac that can't transcribe at all; a sandbox without IOSurface may still fetch one for later.
func refuseModelDownloadOnIntel() {
    if case .needsAppleSilicon? = WhisperKitEngine.unavailable { fail("error: \(TranscriptionError.needsAppleSilicon.localizedDescription)") }
}

func downloadModel(_ source: TranscriptionModel.Source, store: URL, policy: ModelDownloadPolicy, maxBytes: Int64?) async {
    refuseModelDownloadOnIntel()
    let reported = Mutex(-1)
    do {
        _ = try await TranscriptionModel.download(source, maxBytes: maxBytes, store: store, policy: policy) { fraction in
            let percent = Int(fraction * 100) / 5 * 5
            if reported.withLock({ last in defer { last = max(last, percent) }; return percent > last }) { log("  \(percent)%") }
        }
    } catch {
        fail("error: \(error.localizedDescription)")
    }
}

func downloadSpeakerModel(store: URL, policy: ModelDownloadPolicy) async {
    refuseModelDownloadOnIntel()
    do {
        _ = try await SpeakerModel.download(store: store, policy: policy)
    } catch {
        fail("error: \(error.localizedDescription)")
    }
}

/// What killed runs left behind. Usually there is nothing to look at; a slow volume holds a command up for a second at
/// most, and what isn't done by then is left to the next one.
func recoverTemporaryFolders() {
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        TemporaryFolder.recover()
        done.signal()
    }
    _ = done.wait(timeout: .now() + 1)
}

let argv = CommandLine.arguments
guard argv.count >= 2 else { fail(usage) }
switch argv[1] {
case "--help", "-h", "help":
    print(usage)
    exit(0)
case "--version":
    print("nokren \(MCPServer.version)")
    exit(0)
default:
    break
}
let settings = NokrenSettings()
recoverTemporaryFolders()

switch argv[1] {
case "download":
    let args = Arguments(argv.dropFirst(2), valued: ["--audio-format", "--max-height", "--to"],
                         known: ["--audio", "--no-compatible", "--compatible", "--subs", "--playlist", "--no-playlist"])
    var options = settings.download
    if args.flags.contains("--audio") { options.mode = .audio }
    if let format = args.values["--audio-format"] {
        guard let parsed = DownloadOptions.AudioFormat(rawValue: format) else { fail("unknown audio format \(format)") }
        options.audioFormat = parsed
    }
    if let height = args.values["--max-height"] {
        guard let parsed = Int(height), parsed > 0 else { fail("--max-height must be a positive number") }
        options.maxHeight = parsed
    }
    // --compatible was the opt-in before H.264/MP4 became the default; it is still accepted.
    options.preferCompatible = !args.flags.contains("--no-compatible")
    options.subtitles = args.flags.contains("--subs")
    // --no-playlist was the opt-out before the default flipped; it is still accepted and changes nothing.
    options.allowPlaylist = args.flags.contains("--playlist")
    let destination = folder(args.values["--to"]) ?? settings.downloadFolder
    let (links, skipped) = InputClassifier.scan(args.positional.joined(separator: " "))
    for word in skipped { log("skipped, not a web link: \(word)") }
    guard !links.isEmpty else { fail("no http(s) links given\n\(usage)") }
    let ok = await run(links.map { .download(DownloadRequest(url: $0, destination: destination, options: options)) }, concurrency: 3)
    exit(ok ? 0 : 1)

case "convert":
    let args = Arguments(argv.dropFirst(2), valued: ["--format", "--quality", "--max-size", "--to"], known: ["--lossless", "--keep-metadata"])
    var options = settings.image
    if let format = args.values["--format"] {
        guard let parsed = ImageFormat(rawValue: format == "jpg" ? "jpeg" : format) else { fail("unknown format \(format)") }
        options.format = parsed
    }
    if let quality = args.values["--quality"] {
        guard let parsed = Double(quality), (0...100).contains(parsed) else { fail("--quality must be 0-100") }
        options.quality = parsed / 100
    }
    if let size = args.values["--max-size"] {
        guard let parsed = Int(size), parsed > 0 else { fail("--max-size must be a positive number") }
        options.maxPixelSize = parsed
    }
    options.lossless = args.flags.contains("--lossless")
    if args.flags.contains("--keep-metadata") { options.metadata = .keep }
    let destination = folder(args.values["--to"])
    let files = args.positional.map { URL(filePath: ($0 as NSString).expandingTildeInPath) }
    guard !files.isEmpty else { fail("no files given\n\(usage)") }
    let specs = files.map {
        JobSpec.convertImage(ImageConversionRequest(source: $0, destinationDirectory: destination ?? $0.deletingLastPathComponent(), options: options))
    }
    let ok = await run(specs, concurrency: max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
    exit(ok ? 0 : 1)

case "audio":
    let args = Arguments(argv.dropFirst(2), valued: ["--format", "--quality", "--to"], known: ["--reencode"])
    var options = settings.media
    options.purpose = .extractAudio
    if let format = args.values["--format"] {
        let normalized = format == "m4a" ? "aac" : format
        guard let parsed = MediaConversionOptions.AudioFormat(rawValue: normalized) else { fail("unknown audio format \(format)") }
        options.audioFormat = parsed
    }
    if let quality = args.values["--quality"] {
        guard let parsed = Int(quality), (48...320).contains(parsed) else { fail("--quality must be 48-320 kbps") }
        options.audioQuality = .kilobitsPerSecond(parsed)
    }
    options.copyAudioWhenPossible = !args.flags.contains("--reencode")
    let destination = folder(args.values["--to"])
    let files = args.positional.map { URL(filePath: ($0 as NSString).expandingTildeInPath) }
    guard !files.isEmpty else { fail("no files given\n\(usage)") }
    let specs = files.map {
        JobSpec.convertMedia(MediaConversionRequest(source: $0, destinationDirectory: destination ?? $0.deletingLastPathComponent(), options: options))
    }
    let ok = await run(specs, concurrency: 3)
    exit(ok ? 0 : 1)

case "video":
    let args = Arguments(argv.dropFirst(2), valued: ["--format", "--codec", "--quality", "--max-height", "--to"], known: ["--copy"])
    var options = settings.media
    options.purpose = .convertVideo
    if let format = args.values["--format"] {
        guard let parsed = MediaConversionOptions.VideoContainer(rawValue: format) else { fail("unknown container \(format)") }
        options.container = parsed
    }
    if let codec = args.values["--codec"] {
        guard let parsed = MediaConversionOptions.VideoCodec(rawValue: codec) else { fail("unknown codec \(codec)") }
        options.codec = parsed
    }
    if let quality = args.values["--quality"] {
        guard let parsed = MediaConversionOptions.VideoQuality(rawValue: quality) else { fail("unknown quality \(quality)") }
        options.videoQuality = parsed
    }
    if let height = args.values["--max-height"] {
        guard let parsed = Int(height), parsed > 0 else { fail("--max-height must be a positive number") }
        options.maxHeight = parsed
    }
    options.copyVideoWhenPossible = args.flags.contains("--copy")
    let destination = folder(args.values["--to"])
    let files = args.positional.map { URL(filePath: ($0 as NSString).expandingTildeInPath) }
    guard !files.isEmpty else { fail("no files given\n\(usage)") }
    let specs = files.map {
        JobSpec.convertMedia(MediaConversionRequest(source: $0, destinationDirectory: destination ?? $0.deletingLastPathComponent(), options: options))
    }
    let ok = await run(specs, concurrency: 2)
    exit(ok ? 0 : 1)

case "transcribe":
    let args = Arguments(argv.dropFirst(2), valued: ["--model", "--language", "--format", "--to", "--max-download-mb", "--vocabulary", "--speakers", "--speaker-names"],
                         known: ["--translate", "--download-model", "--json"])
    // Before any model talk: an Intel Mac or a sandbox without IOSurface can't transcribe, downloaded model or not.
    if let error = WhisperKitEngine.unavailable { fail("error: \(error.localizedDescription)") }
    let maxDownloadBytes = downloadLimit(args)
    let models = TranscriptionModelSettings.current
    let store = models.folder ?? TranscriptionModel.defaultDirectory
    var options = settings.transcription
    if let language = args.values["--language"] {
        guard let code = TranscriptionLanguages.code(for: language) else { fail("unknown language \(language); see nokren languages") }
        options.language = code
    }
    if let model = args.values["--model"] { options.model = TranscriptionModel.shortNames[model] ?? model }
    if options.model == TranscriptionModel.automatic {
        options.model = TranscriptionModel.automaticChoice(language: options.language, store: store) ?? TranscriptionModel.defaultName
        log("Using the \(TranscriptionModel.catalog.first { $0.name == options.model }?.displayName ?? options.model) model.")
    }
    let installed = TranscriptionModel.isValidName(options.model) && TranscriptionModel.isDownloaded(options.model, store: store)
    guard installed || TranscriptionModel.catalog.contains(where: { $0.name == options.model }) else {
        fail("unknown model \(options.model); see nokren models")
    }
    if options.language != TranscriptionLanguages.automatic, options.language != "en", !TranscriptionModel.isMultilingual(options.model, store: store) {
        fail("error: \(TranscriptionError.languageUnsupported(options.language, model: options.model).localizedDescription)")
    }
    options.translatesToEnglish = args.flags.contains("--translate")
    if let vocabulary = args.values["--vocabulary"] { options.vocabulary = vocabulary }
    if let formats = args.values["--format"] {
        let picked = formats.split(separator: ",").compactMap { TranscriptionExport(rawValue: String($0).trimmingCharacters(in: .whitespaces)) }
        guard !picked.isEmpty else { fail("--format must be a comma list of txt,srt,vtt,json") }
        options.exports = Set(picked)
    }
    if let speakers = args.values["--speakers"] {
        options.identifiesSpeakers = true
        if speakers != "auto" {
            guard let count = Int(speakers), (1...SpeakerModel.maxSpeakerCount).contains(count) else {
                fail("--speakers must be auto or 1 to \(SpeakerModel.maxSpeakerCount)")
            }
            options.speakerCount = count
        }
        options.speakerNames = args.values["--speaker-names"].map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) } ?? []
    } else if args.values["--speaker-names"] != nil {
        fail("--speaker-names needs --speakers")
    }
    if options.identifiesSpeakers, !SpeakerModel.isDownloaded(store: store) {
        switch models.policy {
        case .offline:
            fail("the speaker model isn't downloaded and model downloads are off (Nokren › Settings › Transcription)")
        case .ask where !args.flags.contains("--download-model"):
            fail("the speaker model isn't downloaded; add --download-model to fetch it (~\(SpeakerModel.megabytes) MB from huggingface.co)")
        default:
            log("Downloading the speaker model (~\(SpeakerModel.megabytes) MB)…")
            await downloadSpeakerModel(store: store, policy: models.policy)
        }
    }
    if !installed {
        let item = TranscriptionModel.catalog.first { $0.name == options.model }!
        switch models.policy {
        case .offline:
            fail("the \(item.displayName) model isn't downloaded and model downloads are off (Nokren › Settings › Transcription)")
        case .ask where !args.flags.contains("--download-model"):
            fail("the \(item.displayName) model isn't downloaded; add --download-model to fetch it (~\(item.megabytes) MB from huggingface.co)")
        default:
            log("Downloading the \(item.displayName) model (~\(item.megabytes) MB)…")
            await downloadModel(try .catalog(options.model), store: store, policy: models.policy, maxBytes: maxDownloadBytes)
        }
    }
    let destination = folder(args.values["--to"])
    let files = args.positional.map { URL(filePath: ($0 as NSString).expandingTildeInPath) }
    guard !files.isEmpty else { fail("no files given\n\(usage)") }
    let specs = files.map {
        JobSpec.transcribe(TranscriptionRequest(source: $0, destinationDirectory: destination ?? $0.deletingLastPathComponent(), options: options))
    }
    let ok = await run(specs, concurrency: 1, json: args.flags.contains("--json"))
    exit(ok ? 0 : 1)

case "link":
    guard argv.count >= 3, argv[2] == "clean" else { fail(usage) }
    let args = Arguments(argv.dropFirst(3), valued: ["--except", "--strip"], known: ["--json", "--copy"])
    let list: (String) -> [String] = { args.values[$0]?.split(separator: ",").map(String.init) ?? [] }
    let cleaner = LinkCleaner(rules: LinkRules.standard.adding(exceptions: list("--except"), parameters: list("--strip")))
    var inputs = args.positional
    if inputs.isEmpty {
        while let line = readLine() {
            if !line.trimmingCharacters(in: .whitespaces).isEmpty { inputs.append(line) }
        }
    }
    guard !inputs.isEmpty else { fail("no link given\n\(usage)") }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    var results: [LinkCleaning] = []
    for input in inputs {
        let result = cleaner.clean(input)
        results.append(result)
        // One line per input either way, so pipelines stay aligned; invalid input passes through.
        if args.flags.contains("--json") {
            print(String(decoding: try encoder.encode(result), as: UTF8.self))
        } else {
            print(result.cleaned)
            for warning in result.warnings { log("note: \(warning)") }
            if result.status == .invalid { log("error: not a web link: \(result.original)") }
        }
    }
    let links = results.filter { $0.status != .invalid }
    if args.flags.contains("--copy"), !links.isEmpty {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(links.map(\.cleaned).joined(separator: "\n"), forType: .string)
    }
    exit(results.contains { $0.status == .invalid } ? 1 : 0)

case "doc":
    guard argv.count >= 3 else { fail(usage) }
    let interactive = isatty(STDERR_FILENO) == 1
    if ProcessInfo.processInfo.environment["NOKREN_DEBUG"] != "1" { silenceLibraryLogs() }
    let args = Arguments(argv.dropFirst(3), valued: ["--preset", "--password", "--to", "--chunk", "--section", "--pages"], known: ["--json", "--ocr"])
    let json = args.flags.contains("--json")
    let password = args.values["--password"]
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    func emit(_ value: some Encodable) {
        print(String(decoding: (try? encoder.encode(value)) ?? Data("{}".utf8), as: UTF8.self))
    }
    // The app's limits (Settings › General), so the CLI evicts by the same rules; defaults if the app
    // never saved settings.
    let cachePolicy = UserDefaults(suiteName: "app.nokren.Nokren")?.data(forKey: "settings.v1")
        .flatMap { try? JSONDecoder().decode(NokrenSettings.self, from: $0) }?.documentCache ?? DocumentCacheSettings()

    if argv[2] == "cache" {
        struct CacheReport: Encodable {
            var directory: String
            var packages: Int
            var bytes: Int64
            var incomplete: Int
            var limitBytes: Int
            var maxAgeDays: Int
            var removed: Int?
            var freedBytes: Int64?
            var skippedInUse: Int?
        }
        func report(_ cleanup: DocumentCache.Cleanup?) -> CacheReport {
            let entries = DocumentCache.entries()
            return CacheReport(directory: DocumentCache.defaultDirectory.path, packages: entries.count,
                               bytes: entries.reduce(0) { $0 + $1.bytes }, incomplete: entries.filter(\.isIncomplete).count,
                               limitBytes: cachePolicy.limitBytes, maxAgeDays: cachePolicy.maxAgeDays,
                               removed: cleanup?.removed, freedBytes: cleanup?.freedBytes, skippedInUse: cleanup?.skipped)
        }
        let size = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        switch args.positional.first ?? "status" {
        case "status" where args.positional.count <= 1:
            let status = report(nil)
            if json {
                emit(status)
            } else {
                print("\(status.packages) packages, \(size(status.bytes)) in \(status.directory)")
                print("limit: \(status.limitBytes > 0 ? size(Int64(status.limitBytes)) : "none"), unused after: \(status.maxAgeDays > 0 ? "\(status.maxAgeDays) days" : "never")")
            }
        case "clear" where args.positional.count == 1:
            let cleanup = DocumentCache.clear()
            if json {
                emit(report(cleanup))
            } else {
                log("Removed \(cleanup.removed) package\(cleanup.removed == 1 ? "" : "s") (\(size(cleanup.freedBytes))) from \(DocumentCache.defaultDirectory.path)")
                if cleanup.skipped > 0 { log("\(cleanup.skipped) in use, left in place") }
            }
        default:
            fail("doc cache takes status or clear\n\(usage)")
        }
        exit(0)
    }

    let files = args.positional.map { URL(filePath: ($0 as NSString).expandingTildeInPath) }
    guard !files.isEmpty else { fail("no PDF given\n\(usage)") }
    func exitCode(for error: any Error, file: URL) -> Int32 {
        log("error: \(file.lastPathComponent): \(error.localizedDescription)")
        switch error as? DocumentError {
        case .passwordRequired, .wrongPassword: return 3
        default: return 1
        }
    }
    let report: @Sendable (JobProgress) -> Void = { progress in
        if interactive { log(describe(progress)) }
    }
    let converter = DocumentConverter()

    switch argv[2] {
    case "convert":
        var options = DocumentOptions()
        if let preset = args.values["--preset"] {
            guard let parsed = DocumentOptions.Preset(rawValue: preset) else { fail("--preset must be fast, balanced or agent") }
            options.preset = parsed
        }
        options.ocr = args.flags.contains("--ocr")
        let destination = folder(args.values["--to"])
        struct Converted: Encodable {
            var source: String
            var output: String?
            var package: String?
            var pages: Int?
            var tokens: Int?
            var chunks: Int?
            var assets: Int?
            var ocrPages: [Int]?
            var warnings: [DocumentWarning]?
            var error: String?
        }
        var worst: Int32 = 0
        for file in files {
            let request = DocumentConversionRequest(source: file, destinationDirectory: destination ?? file.deletingLastPathComponent(), options: options)
            do {
                // Leased first and kept to exit: `run` then publishes from a cache hit, and neither another
                // process nor the cleanup below can remove a package whose path was printed.
                let cached = try await converter.packageWithLease(for: file, options: options, password: password, progress: report)
                heldLeases.append(cached.lease)
                let outcome = try await converter.run(request, password: password) { _ in }
                let index = try DocumentConverter.index(in: cached.package)
                if json {
                    emit(Converted(source: file.path, output: outcome.outputs.first?.path, package: cached.package.path, pages: index.source.pages,
                                   tokens: index.documentTokens, chunks: index.chunks.count, assets: index.assets.count,
                                   ocrPages: index.pages.filter { $0.source == .ocr }.map(\.page), warnings: index.warnings))
                } else {
                    for output in outcome.outputs { print(output.path) }
                    for note in outcome.notes { log("note: \(file.lastPathComponent): \(note)") }
                }
            } catch {
                worst = max(worst, exitCode(for: error, file: file))
                if json { emit(Converted(source: file.path, error: error.localizedDescription)) }
            }
        }
        DocumentCache.applyPolicy(cachePolicy)
        exit(worst)

    case "inspect", "sections", "read":
        guard files.count == 1, let file = files.first else { fail("\(argv[2]) takes one PDF") }
        // Sections and reading work on the agent package (cached per file content); inspect too, so its
        // numbers match what `read` returns.
        let cached: DocumentConverter.CachedPackage
        do {
            cached = try await converter.packageWithLease(for: file, options: DocumentOptions(preset: .agent), password: password, progress: report)
        } catch {
            exit(exitCode(for: error, file: file))
        }
        // Every branch below ends in exit: the lease lasts as long as the process reads the package.
        heldLeases.append(cached.lease)
        let package = cached.package
        guard let index = try? DocumentConverter.index(in: package) else { fail("error: unreadable package at \(package.path)") }

        if argv[2] == "inspect" {
            struct Inspection: Encodable {
                var source: DocumentPackage.Source
                var title: String?
                var metadata: [String: String]
                var textPages: Int
                var ocrPages: [Int]
                var emptyPages: [Int]
                var outlineEntries: Int
                var sections: Int
                var chunks: Int
                var documentTokens: Int
                var warnings: [DocumentWarning]
                var package: String
            }
            let inspection = Inspection(
                source: index.source, title: index.title, metadata: index.metadata,
                textPages: index.pages.filter { $0.source == .text }.count,
                ocrPages: index.pages.filter { $0.source == .ocr }.map(\.page),
                emptyPages: index.pages.filter { $0.source == .empty }.map(\.page),
                outlineEntries: index.outline.count, sections: index.sections.count, chunks: index.chunks.count,
                documentTokens: index.documentTokens, warnings: index.warnings, package: package.path)
            if json {
                emit(inspection)
            } else {
                print("\(index.source.name): \(index.source.pages) pages, \(inspection.textPages) with text, \(inspection.ocrPages.count) OCR, \(inspection.emptyPages.count) empty")
                if let title = index.title { print("title: \(title)") }
                for (key, value) in index.metadata.sorted(by: { $0.key < $1.key }) where key != "title" { print("\(key): \(value)") }
                print("sections: \(index.sections.count), chunks: \(index.chunks.count), about \(index.documentTokens) tokens")
                print("warnings: \(index.warnings.count)")
                print("package: \(package.path)")
            }
            exit(0)
        }

        if argv[2] == "sections" {
            if json {
                struct Listing: Encodable {
                    var source: DocumentPackage.Source
                    var title: String?
                    var documentTokens: Int
                    var sections: [DocumentPackage.Section]
                    var chunks: [DocumentPackage.Chunk]
                }
                emit(Listing(source: index.source, title: index.title, documentTokens: index.documentTokens, sections: index.sections, chunks: index.chunks))
            } else {
                for chunk in index.chunks {
                    let path = (chunk.path.isEmpty ? [chunk.title] : chunk.path).joined(separator: " › ")
                    let pages = chunk.pages[0] == chunk.pages[1] ? "p. \(chunk.pages[0])" : "pp. \(chunk.pages[0])–\(chunk.pages[1])"
                    print("\(chunk.id)\t\(pages)\t~\(chunk.tokens) tok\t\(path)")
                }
            }
            exit(0)
        }

        // read
        let selection: DocumentReader.Selection
        if let chunk = args.values["--chunk"] {
            selection = .chunk(chunk)
        } else if let section = args.values["--section"] {
            selection = .section(section)
        } else if let pages = args.values["--pages"] {
            let bounds = pages.split(separator: "-").compactMap { Int($0) }
            guard (1...2).contains(bounds.count), bounds[0] >= 1, bounds.last! >= bounds[0] else { fail("--pages takes N or N-M") }
            selection = .pages(bounds[0]...bounds.last!)
        } else {
            fail("read needs --chunk, --section or --pages")
        }
        guard let read = DocumentReader(package: package, index: index).read(selection) else {
            log("error: no such \(selection.label) in \(file.lastPathComponent); list them with: nokren doc sections \"\(file.path)\"")
            exit(4)
        }
        if json {
            emit(read)
        } else {
            print(read.markdown, terminator: read.markdown.hasSuffix("\n") ? "" : "\n")
        }
        exit(0)

    default:
        fail(usage)
    }

case "mcp":
    guard argv.count >= 3, argv[2] == "serve" else { fail(usage) }
    var roots: [String] = []
    var modelLimit = NokrenTools.defaultModelDownloadLimit
    var rest = argv.dropFirst(3).makeIterator()
    while let arg = rest.next() {
        switch (arg, rest.next()) {
        case ("--root", let root?): roots.append(root)
        case ("--max-model-download-mb", let value?):
            guard let megabytes = Int64(value), megabytes >= 0 else { fail("--max-model-download-mb must be 0 or more") }
            modelLimit = megabytes * 1_000_000
        default: fail("mcp serve takes --root DIR (repeatable) and --max-model-download-mb N\n\(usage)")
        }
    }
    let policy: AccessPolicy
    do {
        policy = try AccessPolicy.forLaunch(roots: roots, currentDirectory: FileManager.default.currentDirectoryPath)
    } catch {
        fail("error: \(error.message)")
    }
    await MCPStdio.serve(policy: policy, modelDownloadLimit: modelLimit)

case "models":
    let args = Arguments(argv.dropFirst(2), valued: ["--name", "--repo", "--folder", "--revision", "--tokenizer", "--max-download-mb"], known: ["--json"])
    let models = TranscriptionModelSettings.current
    let store = models.folder ?? TranscriptionModel.defaultDirectory
    switch args.positional.first {
    case nil:
        let installed = TranscriptionModel.installed(store: store)
        struct Row: Encodable { var name: String; var displayName: String; var installed: Bool; var bytes: Int64; var multilingual: Bool }
        var rows = TranscriptionModel.catalog.map { item in
            let model = installed.first { $0.name == item.name }
            return Row(name: TranscriptionModel.shortNames.first { $0.value == item.name }?.key ?? item.name, displayName: item.displayName,
                       installed: model != nil, bytes: model?.bytes ?? Int64(item.megabytes) * 1_000_000, multilingual: item.multilingual)
        }
        rows += installed.filter { $0.catalogItem == nil }.map { Row(name: $0.name, displayName: $0.name, installed: true, bytes: $0.bytes, multilingual: $0.multilingual) }
        // Speaker identification: language-independent, used by --speakers.
        let speakers = SpeakerModel.isDownloaded(store: store)
        rows.append(Row(name: "speakers", displayName: SpeakerModel.displayName, installed: speakers,
                        bytes: speakers ? SpeakerModel.diskUsage(store: store) : Int64(SpeakerModel.megabytes) * 1_000_000, multilingual: true))
        if args.flags.contains("--json") {
            struct Report: Encodable { var store: String; var policy: String; var models: [Row] }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            encoder.keyEncodingStrategy = .convertToSnakeCase
            print(String(decoding: try encoder.encode(Report(store: store.path, policy: models.policy.rawValue, models: rows)), as: UTF8.self))
        } else {
            for row in rows {
                let size = ByteCountFormatter.string(fromByteCount: row.bytes, countStyle: .file)
                let state = row.installed ? "installed, \(size)" : "not downloaded, ~\(size)"
                print("\(row.name.padding(toLength: 15, withPad: " ", startingAt: 0)) \(row.displayName.padding(toLength: 16, withPad: " ", startingAt: 0)) \(state)\(row.multilingual ? "" : ", English only")")
            }
            log("store: \(store.path) (\(ByteCountFormatter.string(fromByteCount: TranscriptionModel.diskUsage(of: store), countStyle: .file)))")
            log("downloads: \(models.policy.rawValue)")
        }
    case "download" where args.positional.count == 2 && args.positional[1] == "speakers":
        await downloadSpeakerModel(store: store, policy: models.policy)
        print(SpeakerModel.folder(store: store).path)
    case "delete" where args.positional.count == 2 && args.positional[1] == "speakers":
        do {
            try SpeakerModel.delete(store: store)
        } catch {
            fail("error: \(error.localizedDescription)")
        }
    case "download":
        let source: TranscriptionModel.Source
        do {
            if let repo = args.values["--repo"] {
                guard let path = args.values["--folder"] else { fail("--repo needs --folder (the model's folder in the repository)") }
                source = try .init(repo: repo, folder: path, revision: args.values["--revision"] ?? "main", tokenizerRepo: args.values["--tokenizer"])
            } else {
                guard args.positional.count == 2 else { fail(usage) }
                source = try .catalog(TranscriptionModel.shortNames[args.positional[1]] ?? args.positional[1])
            }
        } catch {
            fail("error: \(error.localizedDescription)")
        }
        await downloadModel(source, store: store, policy: models.policy, maxBytes: downloadLimit(args))
        print(TranscriptionModel.folder(for: source.name, store: store).path)
    case "import":
        guard args.positional.count == 2 else { fail(usage) }
        do {
            let name = try await TranscriptionModel.importModel(from: URL(filePath: (args.positional[1] as NSString).expandingTildeInPath, directoryHint: .isDirectory),
                                                                as: args.values["--name"], store: store)
            print(TranscriptionModel.folder(for: name, store: store).path)
        } catch {
            fail("error: \(error.localizedDescription)")
        }
    case "delete":
        guard args.positional.count == 2 else { fail(usage) }
        do {
            try TranscriptionModel.delete(TranscriptionModel.shortNames[args.positional[1]] ?? args.positional[1], store: store)
        } catch {
            fail("error: \(error.localizedDescription)")
        }
    default:
        fail(usage)
    }

case "languages":
    let args = Arguments(argv.dropFirst(2), valued: ["--model"], known: ["--json"])
    let store = TranscriptionModelSettings.current.folder ?? TranscriptionModel.defaultDirectory
    let model = args.values["--model"].map { TranscriptionModel.shortNames[$0] ?? $0 }
    let codes = TranscriptionLanguages.supported(multilingual: model.map { TranscriptionModel.isMultilingual($0, store: store) } ?? true)
    let english = Locale(identifier: "en")
    if args.flags.contains("--json") {
        let list = codes.map { ["code": $0, "name": TranscriptionLanguages.name(of: $0, locale: english)] }
        print(String(decoding: try JSONSerialization.data(withJSONObject: list, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self))
    } else {
        for code in codes { print("\(code.padding(toLength: 4, withPad: " ", startingAt: 0)) \(TranscriptionLanguages.name(of: code, locale: english))") }
    }

case "tools":
    if argv.dropFirst(2).first == "install" {
        do {
            log("Downloading yt-dlp and verifying its SHA-256…")
            let version = try await YTDLPInstaller.install()
            log("Installed yt-dlp \(version) to \(Toolchain.managedDirectory.path)")
        } catch {
            fail("error: \(error.localizedDescription)")
        }
    }
    let tools = Toolchain.discover()
    print("yt-dlp: \(tools.ytdlp?.path ?? "missing")")
    print("ffmpeg: \(tools.ffmpeg?.path ?? "missing")")
    print("js runtime: \(tools.jsRuntime.map { "\($0.name) \($0.url.path)" } ?? "missing (some YouTube formats will be unavailable)")")

default:
    fail(usage)
}
