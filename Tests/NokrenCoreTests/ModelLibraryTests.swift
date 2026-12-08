import Foundation
import Testing
@testable import NokrenCore

/// The model store, policies and language table, in temporary stores: never the user's models or settings.
struct ModelLibraryTests {
    let store = FileManager.default.temporaryDirectory.appending(path: "nokren-models-\(UUID().uuidString)", directoryHint: .isDirectory)

    /// The shape of a WhisperKit folder, without weights: enough for listing, not for loading.
    func fakeModel(_ name: String, vocabulary: Int = 51_865, in folder: URL? = nil) throws -> URL {
        let model = (folder ?? store).appending(path: name, directoryHint: .isDirectory)
        for part in TranscriptionModel.requiredModels {
            try FileManager.default.createDirectory(at: model.appending(path: part), withIntermediateDirectories: true)
            try Data([0]).write(to: model.appending(path: part).appending(path: "coremldata.bin"))
        }
        try Data(#"{"model_type": "whisper", "vocab_size": \#(vocabulary)}"#.utf8).write(to: model.appending(path: "config.json"))
        for file in ["tokenizer.json", "tokenizer_config.json"] { try Data("{}".utf8).write(to: model.appending(path: file)) }
        return model
    }

    @Test func savedOptionsFromBeforeLanguageCodesStillDecode() throws {
        let old = try JSONDecoder().decode(TranscriptionOptions.self, from: Data(#"{"model":"openai_whisper-base","language":"russian","exports":["txt"]}"#.utf8))
        #expect(old.language == "ru" && old.model == "openai_whisper-base" && old.exports == [.txt])
        #expect(!old.translatesToEnglish && old.vocabulary.isEmpty)
        let settings = try JSONDecoder().decode(NokrenSettings.self, from: Data(#"{"transcription":{"language":"english"}}"#.utf8))
        #expect(settings.transcription.language == "en" && settings.transcriptionModels.policy == .ask)
    }

    @Test func languagesComeFromWhisperKitsTable() {
        #expect(TranscriptionLanguages.codes.count >= 99)
        #expect(TranscriptionLanguages.codes.contains("uz") && TranscriptionLanguages.codes.contains("yue"))
        #expect(TranscriptionLanguages.code(for: "Uzbek") == "uz")
        #expect(TranscriptionLanguages.code(for: "RU") == "ru")
        #expect(TranscriptionLanguages.code(for: "klingon") == nil)
        #expect(TranscriptionLanguages.supported(multilingual: false) == ["en"])
        #expect(TranscriptionLanguages.name(of: "uz", locale: Locale(identifier: "en")) == "Uzbek")
        #expect(TranscriptionLanguages.name(of: "uz", locale: Locale(identifier: "ru")) == "Узбекский")
    }

    @Test func hubSourcesAreValidatedBeforeAnyRequest() throws {
        let good = try TranscriptionModel.Source(repo: "argmaxinc/whisperkit-coreml", folder: "distil-whisper_distil-large-v3",
                                                 revision: "3f1c2d4e5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0d")
        #expect(good.name == "distil-whisper_distil-large-v3")
        for (repo, folder, revision) in [("../etc", "m", "main"), ("a/b/c", "m", "main"), ("owner/name", "../m", "main"),
                                         ("owner/name", "m", "../main"), ("owner/name", "m", "a/b"), ("owner/name", ".hidden", "main"),
                                         ("owner/name", "m", "-rf"), ("https://x.y/z", "m", "main")] {
            #expect(throws: TranscriptionError.self, "\(repo) \(folder) \(revision)") {
                try TranscriptionModel.Source(repo: repo, folder: folder, revision: revision)
            }
        }
        #expect(throws: TranscriptionError.self) { try TranscriptionModel.Source(repo: "owner/name", folder: "m", tokenizerRepo: "x") }
    }

    @Test func theAppReadsItsOwnSettingsAndToolsReadTheApps() {
        // UserDefaults(suiteName:) is nil for the process's own bundle id; the app and its QA copies use .standard.
        #expect(TranscriptionModelSettings.defaults(bundleID: "app.nokren.Nokren") === UserDefaults.standard)
        #expect(TranscriptionModelSettings.defaults(bundleID: "app.nokren.qa.abc123") === UserDefaults.standard)
        #expect(TranscriptionModelSettings.defaults(bundleID: "app.nokren.cli") !== UserDefaults.standard)
        #expect(TranscriptionModelSettings.defaults(bundleID: nil) !== UserDefaults.standard)
    }

    @Test func deleteTouchesOnlyModelFolders() throws {
        try fakeModel("openai_whisper-base")
        let projects = store.appending(path: "Projects", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: store) }
        #expect(throws: TranscriptionError.modelMissing("Projects")) { try TranscriptionModel.delete("Projects", store: store) }
        #expect(FileManager.default.fileExists(atPath: projects.path))
        try TranscriptionModel.delete("openai_whisper-base", store: store)
        #expect(!FileManager.default.fileExists(atPath: store.appending(path: "openai_whisper-base").path))
    }

    @Test func anotherRepositoryCantReplaceAnInstalledModel() async throws {
        let installed = try fakeModel("openai_whisper-small")
        defer { try? FileManager.default.removeItem(at: store) }
        let impostor = try TranscriptionModel.Source(repo: "someone/whisper", folder: "openai_whisper-small")
        // Refused before any request: the store already has a model of that name.
        await #expect(throws: TranscriptionError.modelInvalid("openai_whisper-small", reason: String(localized: "a model with this name is already installed"))) {
            try await TranscriptionModel.download(impostor, store: store, policy: .automatic)
        }
        #expect(FileManager.default.fileExists(atPath: installed.appending(path: "config.json").path))
    }

    @Test func languageNamesFollowTheTextAroundThem() {
        // The test runner, like the CLI, has only English: notes stay English whatever the system language is.
        #expect(TranscriptionLanguages.name(of: "ru") == "Russian")
    }

    @Test func offlineNeverReachesTheNetwork() async throws {
        await #expect(throws: TranscriptionError.downloadsOff) {
            try await TranscriptionModel.download("openai_whisper-base", store: store, policy: .offline)
        }
        #expect(!FileManager.default.fileExists(atPath: store.path))
    }

    @Test func installedModelsAutomaticChoiceAndDelete() throws {
        defer { try? FileManager.default.removeItem(at: store) }
        _ = try fakeModel("openai_whisper-base")
        _ = try fakeModel("openai_whisper-small.en", vocabulary: 51_864)
        _ = try fakeModel("my-finetune")
        try FileManager.default.createDirectory(at: store.appending(path: "half-done"), withIntermediateDirectories: true)

        let installed = TranscriptionModel.installed(store: store)
        #expect(installed.map(\.name) == ["my-finetune", "openai_whisper-base", "openai_whisper-small.en"])
        #expect(installed.first { $0.name == "openai_whisper-small.en" }?.multilingual == false)
        #expect(TranscriptionModel.isMultilingual("my-finetune", store: store))
        // English prefers small.en over base; any other language can't use an English-only model.
        #expect(TranscriptionModel.automaticChoice(language: "en", store: store) == "openai_whisper-small.en")
        #expect(TranscriptionModel.automaticChoice(language: "uz", store: store) == "openai_whisper-base")
        #expect(TranscriptionModel.automaticChoice(language: "auto", store: store) == "openai_whisper-base")

        try TranscriptionModel.delete("openai_whisper-base", store: store)
        #expect(TranscriptionModel.automaticChoice(language: "uz", store: store) == "my-finetune")
        #expect(throws: TranscriptionError.self) { try TranscriptionModel.delete("../models", store: store) }
        #expect(throws: TranscriptionError.self) { try TranscriptionModel.delete("absent", store: store) }
    }

    @Test func importRefusesWhatIsntAWhisperKitModel() async throws {
        let sources = store.appending(path: "sources", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: store) }
        let target = store.appending(path: "installed", directoryHint: .isDirectory)

        let gguf = sources.appending(path: "ggml-small")
        try FileManager.default.createDirectory(at: gguf, withIntermediateDirectories: true)
        try Data("GGUF".utf8).write(to: gguf.appending(path: "ggml-small.bin"))
        await #expect(throws: TranscriptionError.self) { try await TranscriptionModel.importModel(from: gguf, store: target) }

        let linked = try fakeModel("linked", in: sources)
        try FileManager.default.removeItem(at: linked.appending(path: "tokenizer.json"))
        try FileManager.default.createSymbolicLink(at: linked.appending(path: "tokenizer.json"), withDestinationURL: URL(filePath: "/etc/hosts"))
        do {
            try await TranscriptionModel.importModel(from: linked, store: target)
            Issue.record("a model with a link was imported")
        } catch let TranscriptionError.modelInvalid(_, reason) {
            #expect(reason.contains("link"))
        }
        // Weights that don't load: refused by the real WhisperKit load, and nothing is left in the store.
        let broken = try fakeModel("broken", in: sources)
        await #expect(throws: TranscriptionError.self) { try await TranscriptionModel.importModel(from: broken, store: target) }
        await #expect(throws: TranscriptionError.self) { try await TranscriptionModel.importModel(from: broken, as: "../x", store: target) }
        #expect(TranscriptionModel.installed(store: target).isEmpty)
    }

    @Test func aModelInstalledAgainUnderItsNameIsANewIdentity() throws {
        defer { try? FileManager.default.removeItem(at: store) }
        let first = try fakeModel("same-name")
        let before = try #require(WhisperKitStore.identity(of: first))
        try FileManager.default.removeItem(at: first)
        #expect(WhisperKitStore.identity(of: first) == nil)
        // APFS never reuses an object ID, so the same path is a different folder.
        let second = try fakeModel("same-name")
        #expect(try #require(WhisperKitStore.identity(of: second)) != before)
    }

    @Test func importChecksSizeBeforeCopying() async throws {
        let sources = store.appending(path: "sources", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: store) }
        let target = store.appending(path: "installed", directoryHint: .isDirectory)
        let huge = try fakeModel("huge", in: sources)
        // Sparse: 5 GB of logical size without using the disk.
        let filler = huge.appending(path: "AudioEncoder.mlmodelc/weights/extra.bin")
        try FileManager.default.createDirectory(at: filler.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: filler.path, contents: nil)
        let handle = try FileHandle(forWritingTo: filler)
        try handle.truncate(atOffset: 5_000_000_000)
        try handle.close()
        #expect(TranscriptionModel.diskUsage(of: filler) == 5_000_000_000)

        do {
            try await TranscriptionModel.importModel(from: huge, store: target)
            Issue.record("a 5 GB folder was imported")
        } catch let TranscriptionError.modelTooLarge(_, bytes, limit) {
            #expect(bytes > 5_000_000_000 && limit == TranscriptionModel.customModelLimit)
        }
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: target.path)) ?? []
        #expect(leftovers.isEmpty)
    }

    private struct Echo: TranscriptionEngine {
        func transcribe(audioFile: URL, options: TranscriptionOptions,
                        progress: @escaping @Sendable (JobProgress) -> Void) async throws -> SpeechTranscript {
            SpeechTranscript(segments: [TranscriptionSegment(start: 0, end: 2, text: options.model, language: "uz"),
                                        TranscriptionSegment(start: 2, end: 3, text: "x", language: "ru")],
                             language: "uz", languageConfidence: 0.87)
        }
    }

    @Test func automaticModelAndDetectedLanguageReachTheOutcome() async throws {
        defer { try? FileManager.default.removeItem(at: store) }
        let audio = store.appending(path: "a.aiff")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        let say = try Process.run(URL(filePath: "/usr/bin/say"), arguments: ["-o", audio.path, "hi"])
        say.waitUntilExit()
        var settings = TranscriptionModelSettings()
        settings.folder = store
        var options = TranscriptionOptions()
        options.model = TranscriptionModel.automatic
        options.exports = [.json]
        let request = TranscriptionRequest(source: audio, destinationDirectory: store, options: options)

        let empty = Transcriber(toolchain: Toolchain(ytdlp: nil, ffmpeg: nil, ffprobe: nil, jsRuntime: nil), engine: Echo(), modelSettings: settings)
        await #expect(throws: TranscriptionError.modelMissing(TranscriptionModel.automatic)) { try await empty.run(request) { _ in } }

        _ = try fakeModel("openai_whisper-base")
        let outcome = try await empty.run(request) { _ in }
        #expect(outcome.language == "uz" && outcome.languageConfidence == 0.87)
        #expect(outcome.notes.contains("Model: Base."))
        #expect(outcome.notes.contains { $0.hasPrefix("Detected language: Uzbek (uz) (87%") })
        #expect(outcome.notes.contains { $0.contains("decoded as ru") })
        let json = try String(contentsOf: try #require(outcome.outputs.first), encoding: .utf8)
        #expect(json.contains(#""language" : "ru""#) && json.contains(#""languageConfidence" : 0.87"#))
        #expect(json.contains(#""text" : "openai_whisper-base""#))
    }
}
