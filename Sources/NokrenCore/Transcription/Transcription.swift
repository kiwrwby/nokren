import Foundation
import Synchronization
import WhisperKit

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
    /// A model folder name, or `TranscriptionModel.automatic` for the best one installed.
    public var model: String = TranscriptionModel.defaultName
    /// A Whisper language code ("en", "uz", "yue") or `TranscriptionLanguages.automatic`.
    public var language: String = TranscriptionLanguages.automatic
    public var exports: Set<TranscriptionExport> = [.txt, .srt]
    /// Whisper's translate task: any supported language in, English text out.
    public var translatesToEnglish = false
    /// Words and spellings to expect (names, terms); Whisper conditions its first window on them.
    public var vocabulary = ""
    /// Labels who speaks when, with SpeakerKit's local pyannote models. Off unless asked for.
    public var identifiesSpeakers = false
    /// nil: SpeakerKit decides how many people speak; else exactly this many (1...`SpeakerModel.maxSpeakerCount`).
    public var speakerCount: Int?
    /// Names for the speakers in the order they first speak; the rest stay "Speaker N". Never stored with the model.
    public var speakerNames: [String] = []

    public init() {}

    /// Every field falls back to its default; "english" and "russian" are saved values from before language codes.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = TranscriptionOptions()
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? fallback.model
        let saved = try container.decodeIfPresent(String.self, forKey: .language) ?? fallback.language
        language = ["english": "en", "russian": "ru"][saved] ?? saved
        exports = try container.decodeIfPresent(Set<TranscriptionExport>.self, forKey: .exports) ?? fallback.exports
        translatesToEnglish = try container.decodeIfPresent(Bool.self, forKey: .translatesToEnglish) ?? fallback.translatesToEnglish
        vocabulary = try container.decodeIfPresent(String.self, forKey: .vocabulary) ?? fallback.vocabulary
        identifiesSpeakers = try container.decodeIfPresent(Bool.self, forKey: .identifiesSpeakers) ?? fallback.identifiesSpeakers
        speakerCount = try container.decodeIfPresent(Int.self, forKey: .speakerCount)
        speakerNames = try container.decodeIfPresent([String].self, forKey: .speakerNames) ?? fallback.speakerNames
    }
}

public enum TranscriptionExport: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case txt, srt, vtt, json

    public var id: String { rawValue }
}

public struct TranscriptionSegment: Codable, Sendable, Hashable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String
    /// The language Whisper decoded this segment's VAD chunk in, when it detected one per chunk.
    public var language: String?
    /// Who speaks, numbered from 1 in the order they first speak in this recording; nil without speaker labels or
    /// where no speaker could be matched. The numbers mean nothing across recordings.
    public var speaker: Int?

    public init(start: TimeInterval, end: TimeInterval, text: String, language: String? = nil, speaker: Int? = nil) {
        self.start = start
        self.end = end
        self.text = text
        self.language = language
        self.speaker = speaker
    }
}

public struct SpeechTranscript: Sendable {
    public var segments: [TranscriptionSegment]
    /// The language with the most speech, or the one asked for.
    public var language: String?
    /// Whisper's probability for the language it detected in the first 30 s; nil when the language was given or the
    /// model is English-only.
    public var languageConfidence: Double?
    /// How many speakers the labels tell apart; nil when speaker labels weren't asked for.
    public var speakers: Int?

    public init(segments: [TranscriptionSegment], language: String?, languageConfidence: Double? = nil, speakers: Int? = nil) {
        self.segments = segments
        self.language = language
        self.languageConfidence = languageConfidence
        self.speakers = speakers
    }
}

public protocol TranscriptionEngine: Sendable {
    /// Called before any audio is prepared.
    func checkAvailability() throws
    func transcribe(audioFile: URL, options: TranscriptionOptions,
                    progress: @escaping @Sendable (JobProgress) -> Void) async throws -> SpeechTranscript
}

public extension TranscriptionEngine {
    func checkAvailability() throws {}
}

public enum TranscriptionError: Error, LocalizedError, DiagnosticError, Equatable {
    case modelMissing(String)
    case modelInvalid(String, reason: String)
    case sourceInvalid(String)
    case downloadsOff
    case languageUnsupported(String, model: String)
    case modelDownloadFailed(String)
    case modelTooLarge(String, bytes: Int64, limit: Int64)
    case notEnoughSpace(String, needed: Int64, available: Int64)
    case computeUnavailable
    case needsAppleSilicon
    case noSpeech(String)
    case speakerModelMissing
    case speakerModelDownloadFailed(String)
    case speakerCountInvalid(Int)
    case engineFailed(String, log: [String])

    public var errorDescription: String? {
        switch self {
        case .modelMissing(let name):
            name == TranscriptionModel.automatic
                ? String(localized: "No transcription model is installed. Download one in Settings › Transcription.")
                : String(localized: "The “\(name)” transcription model isn't downloaded. Download it in Settings › Transcription or the Transcribe options.")
        case .modelInvalid(let name, let reason):
            String(localized: "“\(name)” can't be used as a transcription model: \(reason).")
        case .sourceInvalid(let reason):
            "\(reason)."
        case .downloadsOff:
            String(localized: "Model downloads are off (Settings › Transcription › Model Downloads: Offline Only).")
        case .languageUnsupported(let code, let model):
            String(localized: "“\(model)” can't transcribe \(TranscriptionLanguages.name(of: code)) (\(code)); it's an English-only model. Pick a multilingual model or Detect.")
        case .modelDownloadFailed(let reason):
            String(localized: "Couldn't download the transcription model: \(reason)")
        case .modelTooLarge(let name, let bytes, let limit):
            String(localized: "The \(name) model is \(megabytes(bytes)), over the download limit of \(megabytes(limit)).")
        case .notEnoughSpace(let name, let needed, let available):
            String(localized: "Not enough free space for the \(name) model: it needs \(megabytes(needed)) including headroom, \(megabytes(available)) is free.")
        case .computeUnavailable:
            String(localized: "On-device transcription can't run in this process: Core ML needs IOSurface access, which agent sandboxes such as Codex workspace-write block. Run the transcription outside the sandbox.")
        case .needsAppleSilicon:
            String(localized: "On-device transcription needs a Mac with Apple silicon in this version.")
        case .noSpeech(let name):
            String(localized: "No speech was found in “\(name)”.")
        case .speakerModelMissing:
            String(localized: "The speaker identification model isn't downloaded. Download it in Settings › Transcription.")
        case .speakerModelDownloadFailed(let reason):
            String(localized: "Couldn't download the speaker identification model: \(reason)")
        case .speakerCountInvalid(let count):
            String(localized: "\(count) isn't a number of speakers Nokren can look for; use 1 to \(SpeakerModel.maxSpeakerCount), or let it decide.")
        case .engineFailed(let name, _):
            String(localized: "Transcription of “\(name)” failed.")
        }
    }

    private func megabytes(_ bytes: Int64) -> String { "\(bytes / 1_000_000) MB" }

    public var log: [String] {
        if case .engineFailed(_, let tail) = self { tail } else { [] }
    }
}

/// Sizes are the summed file sizes of each Hub folder plus its tokenizer (checked against huggingface.co 2026-11-30).
public enum TranscriptionModel {
    public struct CatalogItem: Sendable, Identifiable {
        public let name: String
        public let displayName: String
        public let megabytes: Int
        public let note: String
        public let tokenizerRepo: String
        public let multilingual: Bool
        public var id: String { name }
    }

    /// `TranscriptionOptions.model` for "the best model installed", resolved when a job starts.
    public static let automatic = "auto"
    public static let defaultName = "openai_whisper-small"
    public static let shortNames = ["tiny": "openai_whisper-tiny", "base": "openai_whisper-base", "base.en": "openai_whisper-base.en",
                                    "small": "openai_whisper-small", "small.en": "openai_whisper-small.en",
                                    "large-v3-turbo": "openai_whisper-large-v3-v20240930_turbo_632MB", "large-v3": "openai_whisper-large-v3"]
    // `openai_whisper-large-v3_turbo` in the repo is large-v3 with a full 32-layer decoder (3.2 GB),
    // not OpenAI's large-v3-turbo; the real turbo is the v20240930 build.
    public static let catalog: [CatalogItem] = [
        CatalogItem(name: "openai_whisper-tiny", displayName: "Tiny", megabytes: 79,
                    note: String(localized: "Smallest, for quick drafts"), tokenizerRepo: "openai/whisper-tiny", multilingual: true),
        CatalogItem(name: "openai_whisper-base", displayName: "Base", megabytes: 149,
                    note: String(localized: "Fastest, rough punctuation"), tokenizerRepo: "openai/whisper-base", multilingual: true),
        CatalogItem(name: "openai_whisper-base.en", displayName: String(localized: "Base (English)"), megabytes: 148,
                    note: String(localized: "English only, more accurate than Base on English"), tokenizerRepo: "openai/whisper-base.en", multilingual: false),
        CatalogItem(name: "openai_whisper-small", displayName: "Small", megabytes: 489,
                    note: String(localized: "Good balance"), tokenizerRepo: "openai/whisper-small", multilingual: true),
        CatalogItem(name: "openai_whisper-small.en", displayName: String(localized: "Small (English)"), megabytes: 488,
                    note: String(localized: "English only"), tokenizerRepo: "openai/whisper-small.en", multilingual: false),
        CatalogItem(name: "openai_whisper-large-v3-v20240930_turbo_632MB", displayName: "Large v3 Turbo", megabytes: 648,
                    note: String(localized: "Best accuracy for its size (quantized)"), tokenizerRepo: "openai/whisper-large-v3", multilingual: true),
        CatalogItem(name: "openai_whisper-large-v3", displayName: "Large v3", megabytes: 3093,
                    note: String(localized: "Maximum accuracy, slow"), tokenizerRepo: "openai/whisper-large-v3", multilingual: true),
    ]

    public static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Nokren/models", directoryHint: .isDirectory)
    }

    /// Where models live: the folder chosen in Settings, else `defaultDirectory`.
    public static var modelsDirectory: URL { TranscriptionModelSettings.current.folder ?? defaultDirectory }

    public static func folder(for name: String, store: URL = modelsDirectory) -> URL {
        store.appending(path: name, directoryHint: .isDirectory)
    }

    public static func isDownloaded(_ name: String, store: URL = modelsDirectory) -> Bool {
        let folder = folder(for: name, store: store)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        let names = Set(files.map(\.lastPathComponent))
        return names.isSuperset(of: requiredModels) && names.isSuperset(of: requiredFiles)
    }

    /// A folder's files, or a single file's size.
    public static func diskUsage(of folder: URL = modelsDirectory) -> Int64 {
        let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if values?.isDirectory == false { return Int64(values?.fileSize ?? 0) }
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        }
        return total
    }

    /// Where a model comes from on the Hugging Face Hub.
    public struct Source: Sendable, Equatable {
        public let repo: String
        /// The model's folder in the repository; its last component names the installed model.
        public let folder: String
        public let revision: String
        /// nil: the tokenizer files must sit in `folder`.
        public let tokenizerRepo: String?

        public var name: String { String(folder.split(separator: "/").last ?? "") }

        /// Checks every part before any request: they end up in URLs and file names.
        public init(repo: String, folder: String, revision: String = "main", tokenizerRepo: String? = nil) throws {
            let segment = /[A-Za-z0-9][A-Za-z0-9._-]{0,95}/
            func isRepo(_ value: String) -> Bool {
                let parts = value.split(separator: "/", omittingEmptySubsequences: false)
                return parts.count == 2 && parts.allSatisfy { $0.wholeMatch(of: segment) != nil && !$0.contains("..") }
            }
            guard isRepo(repo) else { throw TranscriptionError.sourceInvalid(String(localized: "“\(repo)” isn't a Hugging Face repository (owner/name)")) }
            if let tokenizerRepo, !isRepo(tokenizerRepo) {
                throw TranscriptionError.sourceInvalid(String(localized: "“\(tokenizerRepo)” isn't a Hugging Face repository (owner/name)"))
            }
            let folders = folder.split(separator: "/", omittingEmptySubsequences: false)
            guard !folders.isEmpty, folders.count <= 4, folders.allSatisfy({ $0.wholeMatch(of: segment) != nil && !$0.contains("..") }),
                  TranscriptionModel.isValidName(String(folders.last!)) else {
                throw TranscriptionError.sourceInvalid(String(localized: "“\(folder)” isn't a model folder in the repository"))
            }
            // A branch or tag name, or a full commit hash; never a path.
            guard revision.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]{0,99}/) != nil, !revision.contains("..") else {
                throw TranscriptionError.sourceInvalid(String(localized: "“\(revision)” isn't a revision (a branch, tag or commit)"))
            }
            self.repo = repo
            self.folder = folder
            self.revision = revision
            self.tokenizerRepo = tokenizerRepo
        }

        public static func catalog(_ name: String) throws -> Source {
            guard let item = TranscriptionModel.catalog.first(where: { $0.name == name }) else {
                throw TranscriptionError.modelDownloadFailed(String(localized: "\(name) isn't a known model"))
            }
            return try Source(repo: modelRepo, folder: name, tokenizerRepo: item.tokenizerRepo)
        }
    }

    public struct DownloadPlan: Sendable, Equatable {
        public struct File: Sendable, Equatable {
            public let repo: String
            public let path: String
            public let bytes: Int64
            /// The listing's hash: SHA-256 of the content for Git LFS files, else Git's blob SHA-1.
            var sha256: String? = nil
            var blobID: String? = nil
        }
        public let files: [File]
        public var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
    }

    static let hubEndpoint = URL(string: "https://huggingface.co")!
    static let modelRepo = "argmaxinc/whisperkit-coreml"
    static let tokenizerFiles = ["tokenizer.json", "tokenizer_config.json"]
    static let diskHeadroom: Int64 = 256 << 20

    public static func plan(_ name: String) async throws -> DownloadPlan {
        try await plan(.catalog(name))
    }

    /// Only the files a WhisperKit model needs are planned: the compiled models' contents and the JSON configs.
    /// Nothing from a repository is ever executed; other files are never fetched.
    public static func plan(_ source: Source) async throws -> DownloadPlan {
        let listed = try await listing(repo: source.repo, folder: source.folder, revision: source.revision)
        let model = listed.filter { file in
            let inside = file.path.dropFirst(source.folder.count + 1)
            return requiredModels.contains { inside.hasPrefix($0 + "/") } || (requiredFiles + ["generation_config.json"]).contains(String(inside))
        }
        guard model.contains(where: { $0.path == "\(source.folder)/config.json" }) else {
            throw TranscriptionError.modelDownloadFailed(String(localized: "\(source.repo) has no model at \(source.folder)"))
        }
        let local = Set(model.map { String($0.path.dropFirst(source.folder.count + 1)) })
        if local.isSuperset(of: tokenizerFiles) { return DownloadPlan(files: model) }
        guard let tokenizerRepo = source.tokenizerRepo else {
            throw TranscriptionError.modelDownloadFailed(String(localized: "\(source.folder) has no tokenizer; name the repository it comes from (for example openai/whisper-small)"))
        }
        let tokenizer = try await listing(repo: tokenizerRepo, folder: nil, revision: tokenizerRepo == source.repo ? source.revision : "main")
            .filter { tokenizerFiles.contains($0.path) }
        guard tokenizer.count == tokenizerFiles.count else {
            throw TranscriptionError.modelDownloadFailed(String(localized: "\(tokenizerRepo) has no tokenizer files"))
        }
        return DownloadPlan(files: model + tokenizer)
    }

    private struct TreeEntry: Decodable {
        struct LFS: Decodable { let oid: String }
        let type: String
        let path: String
        let size: Int64
        let oid: String?
        let lfs: LFS?
    }

    static func listing(repo: String, folder: String?, revision: String) async throws -> [DownloadPlan.File] {
        var url = hubEndpoint.appending(path: "api/models/\(repo)/tree/\(revision)")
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
            throw TranscriptionError.modelDownloadFailed(String(localized: "huggingface.co answered HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0) for \(repo)"))
        }
        // The tree API pages at 1,000 entries; a model folder has a few dozen. A second page would mean a partial plan.
        if http.value(forHTTPHeaderField: "Link")?.contains("rel=\"next\"") == true {
            throw TranscriptionError.modelDownloadFailed(String(localized: "\(repo) lists more files than Nokren expects"))
        }
        let entries = try JSONDecoder().decode([TreeEntry].self, from: data)
        return entries.filter { $0.type == "file" }.map {
            DownloadPlan.File(repo: repo, path: $0.path, bytes: $0.size, sha256: $0.lfs?.oid, blobID: $0.lfs == nil ? $0.oid : nil)
        }
    }

    static func unreachable(_ error: any Error) -> String {
        String(localized: "couldn't reach huggingface.co (\(error.localizedDescription)). If Nokren runs inside an agent sandbox without network access, download the model outside it: nokren transcribe --download-model, or the Download button in the app.")
    }

    static func check(_ plan: DownloadPlan, name: String, maxBytes: Int64?, availableBytes: Int64?) throws {
        try check(bytes: plan.totalBytes, name: name, maxBytes: maxBytes, availableBytes: availableBytes)
    }

    static func check(bytes: Int64, name: String, maxBytes: Int64?, availableBytes: Int64?) throws {
        let display = catalog.first { $0.name == name }?.displayName ?? name
        if let maxBytes, bytes > maxBytes {
            throw TranscriptionError.modelTooLarge(display, bytes: bytes, limit: maxBytes)
        }
        if let availableBytes, bytes + diskHeadroom > availableBytes {
            throw TranscriptionError.notEnoughSpace(display, needed: bytes + diskHeadroom, available: availableBytes)
        }
    }

    /// Models from other repositories and imported folders have no size the UI could show first. Large v3, the
    /// largest catalog model, is 3.1 GB; a caller's own limit (`--max-download-mb`) replaces this one.
    static let customModelLimit: Int64 = 4_000_000_000

    static func availableBytes(at folder: URL) -> Int64? {
        // "Important usage" counts space macOS can purge; volumes it doesn't manage (exFAT, FAT) report 0 there.
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return [values?.volumeAvailableCapacityForImportantUsage, values?.volumeAvailableCapacity.map(Int64.init)].compactMap { $0 }.max()
    }

    @discardableResult
    public static func download(_ name: String, maxBytes: Int64? = nil, store: URL = modelsDirectory,
                                policy: ModelDownloadPolicy = TranscriptionModelSettings.current.policy,
                                progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        try await download(.catalog(name), maxBytes: maxBytes, store: store, policy: policy, progress: progress)
    }

    /// Nothing is downloaded unless this is called, and never under the offline policy. The listing comes first, so a
    /// model that is too large fails before any byte moves; a model from outside the catalog is validated (and
    /// loaded once) before it is installed; the finished folder is swapped in with one rename.
    @discardableResult
    public static func download(_ source: Source, maxBytes: Int64? = nil, store: URL = modelsDirectory,
                                policy: ModelDownloadPolicy = TranscriptionModelSettings.current.policy,
                                progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        guard policy != .offline else { throw TranscriptionError.downloadsOff }
        let name = source.name
        let fileManager = FileManager.default
        let fromCatalog = source == (try? Source.catalog(name))
        if !fromCatalog, fileManager.fileExists(atPath: store.appending(path: name, directoryHint: .isDirectory).path) {
            throw TranscriptionError.modelInvalid(name, reason: String(localized: "a model with this name is already installed"))
        }
        do {
            let plan = try await plan(source)
            try fileManager.createDirectory(at: store, withIntermediateDirectories: true)
            try check(plan, name: name, maxBytes: maxBytes ?? (fromCatalog ? nil : customModelLimit), availableBytes: availableBytes(at: store))
            let staging = try TemporaryFolder(in: store)
            defer { staging.remove() }

            let hub = try await fetch(plan, revision: { $0 == source.repo ? source.revision : "main" }, into: staging.url, progress: progress)

            let model = hub.localRepoLocation(HubApiWrapper.Repo(id: source.repo)).appending(path: source.folder, directoryHint: .isDirectory)
            // Without a local tokenizer WhisperKit fetches one on every load into ~/Documents/huggingface.
            // From another repository's root, or this one's: --tokenizer may name the model's own repository.
            if let tokenizerRepo = source.tokenizerRepo, plan.files.contains(where: { $0.repo == tokenizerRepo && tokenizerFiles.contains($0.path) }) {
                let tokenizer = hub.localRepoLocation(HubApiWrapper.Repo(id: tokenizerRepo))
                for file in tokenizerFiles {
                    try fileManager.moveItem(at: tokenizer.appending(path: file), to: model.appending(path: file))
                }
            }
            try Task.checkCancellation()
            if !fromCatalog { try await validate(model, name: name) }

            let target = store.appending(path: name, directoryHint: .isDirectory)
            do {
                try fileManager.moveItem(at: model, to: target)
            } catch {
                // Re-download, or another process (app vs CLI) installed it first: swap in one step. Only the catalog
                // source may replace a model; another repository's folder of the same name would swap the weights.
                guard fileManager.fileExists(atPath: target.path) else { throw error }
                guard fromCatalog else {
                    throw TranscriptionError.modelInvalid(name, reason: String(localized: "a model with this name is already installed"))
                }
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

    /// Downloads every planned file into `staging`, one snapshot per file so progress is byte-accurate, and checks each
    /// against the listing's size and hash: a truncated, swapped or corrupted file never reaches the store.
    static func fetch(_ plan: DownloadPlan, revision: (String) -> String, into staging: URL,
                      progress: (@Sendable (Double) -> Void)?) async throws -> HubApiWrapper {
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
            let done = received
            let snapshot = try await hub.snapshot(from: HubApiWrapper.Repo(id: file.repo), revision: revision(file.repo),
                                                  matching: [globEscaped(file.path)]) {
                report(done + Int64(Double(file.bytes) * $0.fractionCompleted))
            }
            let local = snapshot.appending(path: file.path)
            guard OutputFile.size(of: local) == file.bytes else {
                throw TranscriptionError.modelDownloadFailed(String(localized: "\(file.path) arrived incomplete"))
            }
            try Task.checkCancellation()
            guard try FileDigest.matches(local, sha256: file.sha256, blobID: file.blobID, bytes: file.bytes) else {
                throw TranscriptionError.modelDownloadFailed(String(localized: "\(file.path) doesn't match its checksum on huggingface.co"))
            }
            received += file.bytes
            report(received)
        }
        return hub
    }

    /// The Hub matches with fnmatch(3) and no flags, so a backslash escapes the pattern characters.
    static func globEscaped(_ path: String) -> String {
        path.reduce(into: "") { escaped, character in
            if "\\*?[".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
    }
}
