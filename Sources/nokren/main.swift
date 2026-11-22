import AppKit
import Foundation
import NokrenCore
import Synchronization

// Output contract for launchers (Raycast, Vorssaint script links): result paths on stdout, one per line;
// progress and errors on stderr; exit code 1 if any job failed.

let usage = """
usage:
  nokren download [--audio] [--audio-format original|m4a|mp3|opus|flac] [--max-height N]
                  [--compatible] [--subs] [--no-playlist] [--to DIR] URL...
  nokren convert  [--format jpeg|png|webp|avif|heic|tiff|gif] [--quality 0-100] [--lossless]
                  [--max-size PX] [--keep-metadata] [--to DIR] FILE...
  nokren audio    [--format m4a|mp3|flac|wav|opus] [--quality KBPS] [--reencode] [--to DIR] FILE...
  nokren video    [--format mp4|mkv|webm|mov] [--codec h264|hevc] [--quality high|balanced|compact]
                  [--max-height N] [--copy] [--to DIR] FILE...
  nokren transcribe [--model base|small|large-v3-turbo|large-v3] [--language auto|en|ru]
                  [--format txt,srt,vtt,json] [--download-model] [--to DIR] FILE...
  nokren link clean [--json] [--copy] [--except HOST,...] [--strip PARAM,...] [URL...]
                  (no URL: one per line from stdin; exit 1 if any input isn't a web link)
  nokren tools    [install]
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

func log(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

struct Arguments {
    var flags: Set<String> = []
    var values: [String: String] = [:]
    var positional: [String] = []

    init(_ raw: ArraySlice<String>, valued: Set<String>) {
        var iterator = raw.makeIterator()
        while let arg = iterator.next() {
            if arg == "--" {
                while let rest = iterator.next() { positional.append(rest) }
            } else if valued.contains(arg) {
                guard let value = iterator.next() else { fail("\(arg) needs a value") }
                values[arg] = value
            } else if arg.hasPrefix("--") {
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
    if let speed = progress.bytesPerSecond {
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s")
    }
    if let index = progress.itemIndex, let count = progress.itemCount { parts.append("item \(index)/\(count)") }
    return parts.joined(separator: "  ")
}

func run(_ specs: [JobSpec], concurrency: Int) async -> Bool {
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
                    for output in outcome.outputs { print(output.path) }
                    for note in outcome.notes { log("note: \(name): \(note)") }
                    if let input = outcome.inputBytes, let output = outcome.outputBytes {
                        log("\(name): \(ByteCountFormatter.string(fromByteCount: input, countStyle: .file)) → \(ByteCountFormatter.string(fromByteCount: output, countStyle: .file))")
                    }
                    return true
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

let argv = CommandLine.arguments
guard argv.count >= 2 else { fail(usage) }
let settings = NokrenSettings()

switch argv[1] {
case "download":
    let args = Arguments(argv.dropFirst(2), valued: ["--audio-format", "--max-height", "--to"])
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
    options.preferCompatible = args.flags.contains("--compatible")
    options.subtitles = args.flags.contains("--subs")
    options.allowPlaylist = !args.flags.contains("--no-playlist")
    let destination = folder(args.values["--to"]) ?? settings.downloadFolder
    let links = InputClassifier.links(in: args.positional.joined(separator: " "))
    guard !links.isEmpty else { fail("no http(s) links given\n\(usage)") }
    let ok = await run(links.map { .download(DownloadRequest(url: $0, destination: destination, options: options)) }, concurrency: 3)
    exit(ok ? 0 : 1)

case "convert":
    let args = Arguments(argv.dropFirst(2), valued: ["--format", "--quality", "--max-size", "--to"])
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
    let args = Arguments(argv.dropFirst(2), valued: ["--format", "--quality", "--to"])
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
    let args = Arguments(argv.dropFirst(2), valued: ["--format", "--codec", "--quality", "--max-height", "--to"])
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
    let args = Arguments(argv.dropFirst(2), valued: ["--model", "--language", "--format", "--to"])
    var options = settings.transcription
    if let model = args.values["--model"] {
        let resolved = ["base": "openai_whisper-base", "small": "openai_whisper-small",
                        "large-v3-turbo": "openai_whisper-large-v3-v20240930_turbo_632MB", "large-v3": "openai_whisper-large-v3"][model] ?? model
        guard TranscriptionModel.catalog.contains(where: { $0.name == resolved }) else {
            fail("unknown model \(model); choose one of \(TranscriptionModel.catalog.map(\.displayName).joined(separator: ", "))")
        }
        options.model = resolved
    }
    if let language = args.values["--language"] {
        if language != "auto" {
            let name = ["en": "english", "ru": "russian"][language] ?? language
            guard let parsed = TranscriptionOptions.Language(rawValue: name) else { fail("unknown language \(language)") }
            options.language = parsed
        }
    }
    if let formats = args.values["--format"] {
        let picked = formats.split(separator: ",").compactMap { TranscriptionExport(rawValue: String($0).trimmingCharacters(in: .whitespaces)) }
        guard !picked.isEmpty else { fail("--format must be a comma list of txt,srt,vtt,json") }
        options.exports = Set(picked)
    }
    if !TranscriptionModel.isDownloaded(options.model) {
        let item = TranscriptionModel.catalog.first { $0.name == options.model }
        guard args.flags.contains("--download-model") else {
            fail("the \(item?.displayName ?? options.model) model isn't downloaded; add --download-model to fetch it (~\(item?.megabytes ?? 0) MB from huggingface.co)")
        }
        log("Downloading the \(item?.displayName ?? options.model) model (~\(item?.megabytes ?? 0) MB)…")
        let reported = Mutex(-1)
        do {
            _ = try await TranscriptionModel.download(options.model) { fraction in
                let percent = Int(fraction * 100) / 5 * 5
                let isNew = reported.withLock { last in
                    defer { last = max(last, percent) }
                    return percent > last
                }
                if isNew { log("  \(percent)%") }
            }
        } catch {
            fail("error: \(error.localizedDescription)")
        }
    }
    let destination = folder(args.values["--to"])
    let files = args.positional.map { URL(filePath: ($0 as NSString).expandingTildeInPath) }
    guard !files.isEmpty else { fail("no files given\n\(usage)") }
    let specs = files.map {
        JobSpec.transcribe(TranscriptionRequest(source: $0, destinationDirectory: destination ?? $0.deletingLastPathComponent(), options: options))
    }
    let ok = await run(specs, concurrency: 1)
    exit(ok ? 0 : 1)

case "link":
    guard argv.count >= 3, argv[2] == "clean" else { fail(usage) }
    let args = Arguments(argv.dropFirst(3), valued: ["--except", "--strip"])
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
