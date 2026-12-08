import Foundation
import WhisperKit

/// Whether Nokren may fetch a transcription model. The one place every surface (app, Finder, Shortcuts, CLI, MCP)
/// asks, so an agent's `allow_model_download` can't get past the user's choice.
public enum ModelDownloadPolicy: String, Codable, Sendable, CaseIterable, Identifiable {
    /// A download starts only from an explicit action: the Download button, `--download-model`, or an MCP call
    /// after the agent asked the user.
    case ask
    /// A job that needs a missing model downloads it first.
    case automatic
    /// Never: nothing transcription-related leaves this Mac.
    case offline

    public var id: String { rawValue }
}

/// Saved with the app's settings (`NokrenSettings.transcriptionModels`); the CLI and the MCP server read the app's
/// copy, so a policy or folder set in the app holds everywhere.
public struct TranscriptionModelSettings: Codable, Sendable, Equatable {
    public var policy: ModelDownloadPolicy = .ask
    /// nil: `~/Library/Application Support/Nokren/models`.
    public var folder: URL?

    public init() {}

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        policy = try container.decodeIfPresent(ModelDownloadPolicy.self, forKey: .policy) ?? .ask
        folder = try container.decodeIfPresent(URL.self, forKey: .folder)
    }

    /// The app's saved settings, read fresh: they can change while a CLI or MCP process runs.
    public static var current: TranscriptionModelSettings {
        guard let data = defaults(bundleID: Bundle.main.bundleIdentifier)?.data(forKey: SettingsStore.key),
              let settings = try? JSONDecoder().decode(NokrenSettings.self, from: data) else { return TranscriptionModelSettings() }
        return settings.transcriptionModels
    }

    /// The app (or a QA copy, which has its own domain) reads its own defaults; the CLI and tools read the installed
    /// app's. `UserDefaults(suiteName:)` returns nil for the process's own bundle identifier, so inside the app that
    /// lookup always fell back to the defaults: Automatic, Offline Only and a chosen folder were ignored by its jobs.
    static func defaults(bundleID: String?) -> UserDefaults? {
        guard let bundleID, bundleID.hasPrefix("app.nokren."), bundleID != "app.nokren.cli" else { return UserDefaults(suiteName: "app.nokren.Nokren") }
        return .standard
    }
}

/// Languages come from WhisperKit's own table, so every surface offers exactly what the backend decodes.
public enum TranscriptionLanguages {
    public static let automatic = "auto"

    /// Whisper's codes, each once (the table has aliases such as "burmese" and "myanmar"), sorted.
    public static let codes: [String] = Array(Set(Constants.languages.values)).sorted()

    /// `codes` for a multilingual model; an English-only model decodes English only.
    public static func supported(multilingual: Bool) -> [String] { multilingual ? codes : ["en"] }

    /// The language's name in `locale`, falling back to Whisper's English name. By default the language the
    /// surrounding text is in: the app's, or English in the CLI and the MCP server, whose notes must not switch to
    /// the system's language inside an English sentence.
    public static func name(of code: String, locale: Locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")) -> String {
        // Russian and others name languages in lower case ("узбекский"); a list or a label starts with a capital.
        if let name = locale.localizedString(forLanguageCode: code), name != code { return name.prefix(1).uppercased(with: locale) + name.dropFirst() }
        return Constants.languages.first { $0.value == code }?.key.capitalized ?? code
    }

    /// "auto", a code, or a Whisper language name ("uzbek"), case-insensitive.
    public static func code(for input: String) -> String? {
        let key = input.trimmingCharacters(in: .whitespaces).lowercased()
        if key == automatic { return automatic }
        if codes.contains(key) { return key }
        return Constants.languages[key]
    }
}

public extension TranscriptionModel {
    struct Installed: Sendable, Identifiable, Equatable {
        public let name: String
        public let bytes: Int64
        public let multilingual: Bool
        public var catalogItem: CatalogItem? { TranscriptionModel.catalog.first { $0.name == name } }
        public var id: String { name }
    }

    /// Whisper's multilingual vocabulary has 51,865 tokens (51,866 for large-v3); the English-only models' 51,864.
    static func isMultilingual(_ name: String, store: URL = modelsDirectory) -> Bool {
        if let item = catalog.first(where: { $0.name == name }) { return item.multilingual }
        return multilingual(at: store.appending(path: name, directoryHint: .isDirectory))
    }

    internal static func multilingual(at folder: URL) -> Bool {
        guard let data = try? Data(contentsOf: folder.appending(path: "config.json")),
              let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let vocabulary = config["vocab_size"] as? Int else { return true }
        return vocabulary != 51_864
    }

    /// Every model folder in the store that has what loading needs, catalog or not.
    static func installed(store: URL = modelsDirectory) -> [Installed] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: store, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        return folders.filter { isValidName($0.lastPathComponent) && isDownloaded($0.lastPathComponent, store: store) }
            .map { Installed(name: $0.lastPathComponent, bytes: diskUsage(of: $0), multilingual: multilingual(at: $0)) }
            .sorted { $0.name < $1.name }
    }

    /// Model names become folder names: letters, digits, `.`, `_`, `-`, not starting with a dot.
    static func isValidName(_ name: String) -> Bool {
        name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]{0,127}/) != nil && name != SpeakerModel.name
    }

    /// The best installed model for the language: the catalog's quality order, English-only models only for English.
    static func automaticChoice(language: String, store: URL = modelsDirectory) -> String? {
        let preference = ["openai_whisper-large-v3-v20240930_turbo_632MB", "openai_whisper-small", "openai_whisper-small.en",
                          "openai_whisper-large-v3", "openai_whisper-base", "openai_whisper-base.en", "openai_whisper-tiny"]
        let installed = installed(store: store)
        let usable = installed.filter { $0.multilingual || language == "en" }
        return preference.first { name in usable.contains { $0.name == name } } ?? usable.first?.name
    }

    /// Removes an installed model. Only model folders inside the store with a valid name; a model loaded by a running
    /// transcription stays in memory until it's unloaded.
    static func delete(_ name: String, store: URL = modelsDirectory) throws {
        guard isValidName(name) else { throw TranscriptionError.modelInvalid(name, reason: "that isn't a model name") }
        // Only a folder that holds a model: with the store set to a shared folder, any other folder there is the user's.
        guard isDownloaded(name, store: store) else { throw TranscriptionError.modelMissing(name) }
        try FileManager.default.removeItem(at: store.appending(path: name, directoryHint: .isDirectory))
    }

    /// The files a WhisperKit model folder must have. Anything else in a downloaded or imported folder is dropped.
    internal static let requiredFiles = ["config.json", "tokenizer.json", "tokenizer_config.json"]
    internal static let requiredModels = ["AudioEncoder.mlmodelc", "TextDecoder.mlmodelc", "MelSpectrogram.mlmodelc"]

    /// Checks a candidate model folder without trusting it: no links, the three compiled Core ML models, a Whisper
    /// config, a local tokenizer (else WhisperKit would fetch one), and that the installed WhisperKit loads it.
    static func validate(_ folder: URL, name: String) async throws {
        let fileManager = FileManager.default
        if let link = firstLink(in: folder) {
            throw TranscriptionError.modelInvalid(name, reason: "it contains a link (\(link))")
        }
        for model in requiredModels where !fileManager.fileExists(atPath: folder.appending(path: model).appending(path: "coremldata.bin").path) {
            throw TranscriptionError.modelInvalid(name, reason: String(localized: "\(model) is missing; Nokren runs WhisperKit Core ML models only (not GGUF, PyTorch or safetensors)"))
        }
        for file in requiredFiles where !fileManager.fileExists(atPath: folder.appending(path: file).path) {
            throw TranscriptionError.modelInvalid(name, reason: "\(file) is missing")
        }
        guard let data = try? Data(contentsOf: folder.appending(path: "config.json")),
              let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              config["model_type"] as? String == "whisper" else {
            throw TranscriptionError.modelInvalid(name, reason: "config.json doesn't describe a Whisper model")
        }
        do {
            let kit = try await WhisperKit(WhisperKitConfig(model: name, modelFolder: folder.path, tokenizerFolder: folder,
                                                            verbose: false, logLevel: .none, prewarm: false, load: true, download: false))
            await kit.unloadModels()
        } catch {
            throw TranscriptionError.modelInvalid(name, reason: String(localized: "this WhisperKit version can't load it (\(error.localizedDescription))"))
        }
    }

    private static func firstLink(in folder: URL) -> String? {
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey])
        while let url = walker?.nextObject() as? URL {
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { return url.lastPathComponent }
        }
        return nil
    }

    /// Copies a WhisperKit model folder into the store after `validate`. The original is left alone.
    @discardableResult
    static func importModel(from source: URL, as requested: String? = nil, store: URL = modelsDirectory) async throws -> String {
        let name = requested ?? source.lastPathComponent
        guard isValidName(name) else { throw TranscriptionError.modelInvalid(name, reason: String(localized: "use letters, digits, “.”, “_” and “-” for its name")) }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: store, withIntermediateDirectories: true)
        let target = store.appending(path: name, directoryHint: .isDirectory)
        guard !fileManager.fileExists(atPath: target.path) else {
            throw TranscriptionError.modelInvalid(name, reason: String(localized: "a model with this name is already installed"))
        }
        let items = (requiredFiles + requiredModels + ["generation_config.json"]).map { source.appending(path: $0) }
            .filter { fileManager.fileExists(atPath: $0.path) }
        // Before copying: a folder with extra gigabytes inside a .mlmodelc would otherwise fill the volume first.
        try check(bytes: items.reduce(0) { $0 + diskUsage(of: $1) }, name: name, maxBytes: customModelLimit, availableBytes: availableBytes(at: store))
        let staging = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: store, create: true)
        defer { try? fileManager.removeItem(at: staging) }
        let copy = staging.appending(path: name, directoryHint: .isDirectory)
        try fileManager.createDirectory(at: copy, withIntermediateDirectories: true)
        for item in items {
            try fileManager.copyItem(at: item, to: copy.appending(path: item.lastPathComponent))
        }
        try await validate(copy, name: name)
        do {
            try fileManager.moveItem(at: copy, to: target)
        } catch where fileManager.fileExists(atPath: target.path) {
            // Another import or a download of the same name (app or CLI) finished first; moveItem never replaces it.
            throw TranscriptionError.modelInvalid(name, reason: String(localized: "a model with this name is already installed"))
        }
        return name
    }
}
