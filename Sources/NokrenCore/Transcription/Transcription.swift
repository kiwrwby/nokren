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
    func transcribe(audioFile: URL, options: TranscriptionOptions,
                    progress: @escaping @Sendable (JobProgress) -> Void) async throws -> (segments: [TranscriptionSegment], language: String?)
}

public enum TranscriptionError: Error, LocalizedError, DiagnosticError {
    case modelMissing(String)
    case modelDownloadFailed(String)
    case noSpeech(String)
    case engineFailed(String, log: [String])

    public var errorDescription: String? {
        switch self {
        case .modelMissing(let name):
            "The “\(name)” transcription model isn't downloaded. Pick it in the Transcribe options and press Download."
        case .modelDownloadFailed(let reason):
            "Couldn't download the transcription model: \(reason)"
        case .noSpeech(let name):
            "No speech was found in “\(name)”."
        case .engineFailed(let name, _):
            "Transcription of “\(name)” failed."
        }
    }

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

    /// Total bytes the model store occupies on disk.
    public static func diskUsage() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: modelsDirectory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        }
        return total
    }

    /// Explicit-consent download of a catalog model plus its tokenizer into Nokren's model store.
    /// Nothing is downloaded unless this is called. Files land in a system-managed staging folder on the
    /// same volume and the finished model folder is swapped in with one rename, so an interrupted or
    /// cancelled download never leaves a half-installed model. `progress` is the Hub's file-count
    /// progress (each file weighs the same, partial files count by their bytes), so it advances unevenly.
    @discardableResult
    public static func download(_ name: String, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        guard let item = catalog.first(where: { $0.name == name }) else {
            throw TranscriptionError.modelDownloadFailed("\(name) isn't a known model")
        }
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
            let staging = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: modelsDirectory, create: true)
            defer { try? fileManager.removeItem(at: staging) }

            // Hub reports per chunk; pass on whole-percent steps only.
            let reported = Mutex(-1)
            let report: @Sendable (Double) -> Void = { fraction in
                let percent = Int(fraction * 100)
                if reported.withLock({ last in defer { last = max(last, percent) }; return percent > last }) {
                    progress?(fraction)
                }
            }
            let hub = HubApiWrapper(downloadBase: staging, hfToken: nil, endpoint: "https://huggingface.co")
            // The Hub's fnmatch lets "*" cross "/", so "name/*" pulls the whole model folder, config.json included.
            let snapshot = try await hub.snapshot(from: HubApiWrapper.Repo(id: "argmaxinc/whisperkit-coreml"), matching: ["\(name)/*"]) {
                report(min(0.99, $0.fractionCompleted))
            }
            let model = snapshot.appending(path: name, directoryHint: .isDirectory)
            guard fileManager.fileExists(atPath: model.appending(path: "config.json").path) else {
                throw TranscriptionError.modelDownloadFailed("the repository has no model named \(name)")
            }
            // Without a local tokenizer WhisperKit fetches one on every load into ~/Documents/huggingface.
            let tokenizer = try await hub.snapshot(from: HubApiWrapper.Repo(id: item.tokenizerRepo), matching: ["tokenizer.json", "tokenizer_config.json"])
            for file in ["tokenizer.json", "tokenizer_config.json"] {
                try fileManager.moveItem(at: tokenizer.appending(path: file), to: model.appending(path: file))
            }
            try Task.checkCancellation()

            let target = folder(for: name)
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
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw TranscriptionError.modelDownloadFailed(error.localizedDescription)
        }
    }
}
