import Foundation
import Synchronization
import WhisperKit

/// One transcription job: source media file, options, destination. Codable so history and CLI share it.
public struct TranscriptionRequest: Codable, Sendable, Hashable {
    public var source: URL
    public var destinationDirectory: URL
    public var options: TranscriptionOptions

    public init(source: URL, destinationDirectory: URL, options: TranscriptionOptions) {
        self.source = source
        self.destinationDirectory = destinationDirectory
        self.options = options
    }
}

public struct TranscriptionOptions: Codable, Sendable, Hashable {
    public enum Language: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
        case auto, english, russian

        public var id: String { rawValue }

        /// nil = let the model detect per segment.
        public var whisperCode: String? {
            switch self {
            case .auto: nil
            case .english: "en"
            case .russian: "ru"
            }
        }
    }

    public var model: String = TranscriptionModel.defaultName
    public var language: Language = .auto
    public var exports: Set<TranscriptionExport> = [.txt, .srt]

    public init() {}
}

public enum TranscriptionExport: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case txt, srt, vtt, json

    public var id: String { rawValue }
}

public struct TranscriptionSegment: Codable, Sendable, Hashable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String

    public init(start: TimeInterval, end: TimeInterval, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

/// Replaceable backend boundary: the pipeline below works against this protocol; WhisperKit is the
/// current implementation, but anything that produces timed segments can slot in.
public protocol TranscriptionEngine: Sendable {
    /// Throws when the engine can't run in this process at all; called before any audio is prepared.
    func checkAvailability() throws
    func transcribe(audioFile: URL, options: TranscriptionOptions,
                    progress: @escaping @Sendable (JobProgress) -> Void) async throws -> (segments: [TranscriptionSegment], language: String?)
}

public extension TranscriptionEngine {
    func checkAvailability() throws {}
}

public enum TranscriptionError: Error, LocalizedError, DiagnosticError {
    case modelMissing(String)
    case modelDownloadFailed(String)
    case modelTooLarge(String, bytes: Int64, limit: Int64)
    case notEnoughSpace(String, needed: Int64, available: Int64)
    case computeUnavailable
    case noSpeech(String)
    case engineFailed(String, log: [String])

    public var errorDescription: String? {
        switch self {
        case .modelMissing(let name):
            "The “\(name)” transcription model isn't downloaded. Pick it in the Transcribe options and press Download."
        case .modelDownloadFailed(let reason):
            "Couldn't download the transcription model: \(reason)"
        case .modelTooLarge(let name, let bytes, let limit):
            "The \(name) model is \(megabytes(bytes)), over the download limit of \(megabytes(limit))."
        case .notEnoughSpace(let name, let needed, let available):
            "Not enough free space for the \(name) model: it needs \(megabytes(needed)) including headroom, \(megabytes(available)) is free."
        case .computeUnavailable:
            "On-device transcription can't run in this process: Core ML needs IOSurface access, which agent sandboxes such as "
                + "Codex workspace-write block. Run the transcription outside the sandbox."
        case .noSpeech(let name):
            "No speech was found in “\(name)”."
        case .engineFailed(let name, _):
            "Transcription of “\(name)” failed."
        }
    }

    private func megabytes(_ bytes: Int64) -> String { "\(bytes / 1_000_000) MB" }

    public var log: [String] {
        if case .engineFailed(_, let tail) = self { tail } else { [] }
    }
}

/// Curated multilingual (RU + EN) WhisperKit Core ML models. Names are folder names in
/// argmaxinc/whisperkit-coreml; sizes are the summed file sizes of that folder on the Hub, shown before
/// any download. Each model also needs the matching OpenAI tokenizer, fetched in the same download.
public enum TranscriptionModel {
    public struct CatalogItem: Sendable, Identifiable {
        public let name: String
        public let displayName: String
        public let megabytes: Int
        public let note: String
        /// HuggingFace repo with `tokenizer.json` for this model's vocabulary.
        public let tokenizerRepo: String
        public var id: String { name }
    }

    public static let defaultName = "openai_whisper-small"
    /// Short names the CLI and the MCP server accept, mapped to catalog names.
    public static let shortNames = ["base": "openai_whisper-base", "small": "openai_whisper-small",
                                    "large-v3-turbo": "openai_whisper-large-v3-v20240930_turbo_632MB", "large-v3": "openai_whisper-large-v3"]
    // `openai_whisper-large-v3_turbo` in the repo is large-v3 with a full 32-layer decoder (3.2 GB),
    // not OpenAI's large-v3-turbo; the real turbo is the v20240930 build.
    public static let catalog: [CatalogItem] = [
        CatalogItem(name: "openai_whisper-base", displayName: "Base", megabytes: 150,
                    note: "Fastest, rough punctuation", tokenizerRepo: "openai/whisper-base"),
        CatalogItem(name: "openai_whisper-small", displayName: "Small", megabytes: 490,
                    note: "Good balance", tokenizerRepo: "openai/whisper-small"),
        CatalogItem(name: "openai_whisper-large-v3-v20240930_turbo_632MB", displayName: "Large v3 Turbo", megabytes: 650,
                    note: "Best accuracy for its size (quantized)", tokenizerRepo: "openai/whisper-large-v3"),
        CatalogItem(name: "openai_whisper-large-v3", displayName: "Large v3", megabytes: 3095,
                    note: "Maximum accuracy, slow", tokenizerRepo: "openai/whisper-large-v3"),
    ]

    public static var modelsDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Nokren/models", directoryHint: .isDirectory)
    }

    public static func folder(for name: String) -> URL {
        modelsDirectory.appending(path: name, directoryHint: .isDirectory)
    }

    public static func isDownloaded(_ name: String) -> Bool {
        let folder = folder(for: name)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        let names = Set(files.map(\.lastPathComponent))
        return files.contains { $0.pathExtension == "mlmodelc" } && names.isSuperset(of: ["config.json", "tokenizer.json", "tokenizer_config.json"])
    }

    /// Bytes on disk under `folder` (the whole store by default, or one model's folder).
    public static func diskUsage(of folder: URL = modelsDirectory) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        }
        return total
    }

    /// What a download fetches, from the Hub's file listing. Exact sizes drive the size limit, the free-space
    /// check, byte-accurate progress and the size check of every file that arrives.
    public struct DownloadPlan: Sendable, Equatable {
        public struct File: Sendable, Equatable {
            public let repo: String
            public let path: String
            public let bytes: Int64
        }
        public let files: [File]
        public var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
    }

    static let hubEndpoint = URL(string: "https://huggingface.co")!
    static let modelRepo = "argmaxinc/whisperkit-coreml"
    static let tokenizerFiles = ["tokenizer.json", "tokenizer_config.json"]
    /// Free space kept beyond the model itself, so a download never fills the volume to the last byte.
    static let diskHeadroom: Int64 = 256 << 20

    /// Lists the files of a catalog model and its tokenizer with their sizes. One request per repository.
    public static func plan(_ name: String) async throws -> DownloadPlan {
        guard let item = catalog.first(where: { $0.name == name }) else {
            throw TranscriptionError.modelDownloadFailed("\(name) isn't a known model")
        }
        let model = try await listing(repo: modelRepo, folder: name)
        guard model.contains(where: { $0.path == "\(name)/config.json" }) else {
            throw TranscriptionError.modelDownloadFailed("the repository has no model named \(name)")
        }
        let tokenizer = try await listing(repo: item.tokenizerRepo, folder: nil).filter { tokenizerFiles.contains($0.path) }
        guard tokenizer.count == tokenizerFiles.count else {
            throw TranscriptionError.modelDownloadFailed("\(item.tokenizerRepo) has no tokenizer files")
        }
        return DownloadPlan(files: model + tokenizer)
    }

    private struct TreeEntry: Decodable {
        let type: String
        let path: String
        let size: Int64
    }

    private static func listing(repo: String, folder: String?) async throws -> [DownloadPlan.File] {
        var url = hubEndpoint.appending(path: "api/models/\(repo)/tree/main")
        if let folder { url = url.appending(path: folder).appending(queryItems: [URLQueryItem(name: "recursive", value: "true")]) }
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.data(from: url)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw TranscriptionError.modelDownloadFailed(unreachable(error))
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw TranscriptionError.modelDownloadFailed("huggingface.co answered HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0) for \(repo)")
        }
        // The tree API pages at 1,000 entries; a model folder has a few dozen. A second page would mean a partial plan.
        if http.value(forHTTPHeaderField: "Link")?.contains("rel=\"next\"") == true {
            throw TranscriptionError.modelDownloadFailed("\(repo) lists more files than Nokren expects")
        }
        let entries = try JSONDecoder().decode([TreeEntry].self, from: data)
        return entries.filter { $0.type == "file" }.map { DownloadPlan.File(repo: repo, path: $0.path, bytes: $0.size) }
    }

    static func unreachable(_ error: any Error) -> String {
        "couldn't reach huggingface.co (\(error.localizedDescription)). If Nokren runs inside an agent sandbox without network access, "
            + "download the model outside it: nokren transcribe --download-model, or the Download button in the app."
    }

    /// Refuses a plan over `maxBytes`, or one that wouldn't fit on the store's volume with headroom to spare.
    static func check(_ plan: DownloadPlan, name: String, maxBytes: Int64?, availableBytes: Int64?) throws {
        let display = catalog.first { $0.name == name }?.displayName ?? name
        if let maxBytes, plan.totalBytes > maxBytes {
            throw TranscriptionError.modelTooLarge(display, bytes: plan.totalBytes, limit: maxBytes)
        }
        if let availableBytes, plan.totalBytes + diskHeadroom > availableBytes {
            throw TranscriptionError.notEnoughSpace(display, needed: plan.totalBytes + diskHeadroom, available: availableBytes)
        }
    }

    static func availableBytes(at folder: URL) -> Int64? {
        (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    /// Explicit-consent download of a catalog model plus its tokenizer into the model store. Nothing is
    /// downloaded unless this is called. The Hub listing comes first: a model over `maxBytes`, or one the
    /// volume has no room for, fails before any model byte moves. Files land in a system-managed staging
    /// folder on the same volume, each is checked against its listed size, and the finished model folder is
    /// swapped in with one rename, so an interrupted or cancelled download never leaves a half-installed
    /// model. `progress` is bytes received over the plan's total, in whole-percent steps.
    @discardableResult
    public static func download(_ name: String, maxBytes: Int64? = nil, store: URL = modelsDirectory,
                                progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        let fileManager = FileManager.default
        do {
            let plan = try await plan(name)
            try fileManager.createDirectory(at: store, withIntermediateDirectories: true)
            try check(plan, name: name, maxBytes: maxBytes, availableBytes: availableBytes(at: store))
            let staging = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: store, create: true)
            defer { try? fileManager.removeItem(at: staging) }

            let reported = Mutex(-1)
            let total = Double(max(plan.totalBytes, 1))
            let report: @Sendable (Int64) -> Void = { received in
                let fraction = min(0.99, Double(received) / total)
                let percent = Int(fraction * 100)
                if reported.withLock({ last in defer { last = max(last, percent) }; return percent > last }) {
                    progress?(fraction)
                }
            }
            let hub = HubApiWrapper(downloadBase: staging, hfToken: nil, endpoint: hubEndpoint.absoluteString)
            var received: Int64 = 0
            for file in plan.files {
                let repo = HubApiWrapper.Repo(id: file.repo)
                // One file per snapshot: its progress is that file's bytes, so the sum is byte-accurate.
                let done = received
                let snapshot = try await hub.snapshot(from: repo, matching: [globEscaped(file.path)]) {
                    report(done + Int64(Double(file.bytes) * $0.fractionCompleted))
                }
                let local = snapshot.appending(path: file.path)
                guard OutputFile.size(of: local) == file.bytes else {
                    throw TranscriptionError.modelDownloadFailed("\(file.path) arrived incomplete")
                }
                received += file.bytes
                report(received)
            }

            let model = hub.localRepoLocation(HubApiWrapper.Repo(id: modelRepo)).appending(path: name, directoryHint: .isDirectory)
            guard let item = catalog.first(where: { $0.name == name }) else { throw TranscriptionError.modelMissing(name) }
            let tokenizer = hub.localRepoLocation(HubApiWrapper.Repo(id: item.tokenizerRepo))
            // Without a local tokenizer WhisperKit fetches one on every load into ~/Documents/huggingface.
            for file in tokenizerFiles {
                try fileManager.moveItem(at: tokenizer.appending(path: file), to: model.appending(path: file))
            }
            try Task.checkCancellation()

            let target = store.appending(path: name, directoryHint: .isDirectory)
            do {
                try fileManager.moveItem(at: model, to: target)
            } catch {
                // Re-download, or another process (app vs CLI) installed it first: swap in one step.
                guard fileManager.fileExists(atPath: target.path) else { throw error }
                _ = try fileManager.replaceItemAt(target, withItemAt: model)
            }
            progress?(1)
            return target
        } catch let error as TranscriptionError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            if Task.isCancelled { throw CancellationError() }
            throw TranscriptionError.modelDownloadFailed(unreachable(error))
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw TranscriptionError.modelDownloadFailed(error.localizedDescription)
        }
    }

    /// The Hub matches with fnmatch(3) and no flags, so a backslash escapes the pattern characters.
    static func globEscaped(_ path: String) -> String {
        path.reduce(into: "") { escaped, character in
            if "\\*?[".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
    }
}
