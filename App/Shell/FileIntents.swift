import AppIntents
import AppKit
import NokrenCore

/// Shortcuts actions run in the app's own JobQueue with the saved settings, like Finder services, and return the
/// finished files so a shortcut can pass them on.
struct ConvertFilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Convert Files"
    static let description = IntentDescription("Converts images, audio, video and PDFs with the settings saved in Nokren and returns the results. Originals are never changed.")

    @Parameter(title: "Files", supportedContentTypes: [.image, .audiovisualContent, .pdf])
    var files: [IntentFile]

    static var parameterSummary: some ParameterSummary {
        Summary("Convert \(\.$files)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        .result(value: try await run(files, transcribe: false))
    }
}

struct TranscribeIntent: AppIntent {
    static let title: LocalizedStringResource = "Transcribe"
    static let description = IntentDescription("Transcribes audio and video on this Mac with the model and formats chosen in Nokren and returns the transcripts.")

    @Parameter(title: "Files", supportedContentTypes: [.audiovisualContent])
    var files: [IntentFile]

    static var parameterSummary: some ParameterSummary {
        Summary("Transcribe \(\.$files)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        .result(value: try await run(files, transcribe: true))
    }
}

struct DownloadLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Download Video or Audio"
    static let description = IntentDescription("Downloads the video or audio of a web page with yt-dlp and the download settings saved in Nokren, and returns the files.")

    @Parameter(title: "Link")
    var link: URL

    static var parameterSummary: some ParameterSummary {
        Summary("Download \(\.$link)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let model = try runningModel()
        guard let job = model.startQuickDownloads(link.absoluteString).first else { throw IntentFailure.notALink }
        return .result(value: try await model.outputs(of: [job]).map { IntentFile(fileURL: $0) })
    }
}

/// With Shortcuts' "Use as Quick Action" this puts any preset in Finder's Quick Actions menu.
struct ApplyPresetIntent: AppIntent {
    static let title: LocalizedStringResource = "Apply Preset"
    static let description = IntentDescription("Runs a Nokren preset on files and returns the files its last step writes. Originals are never changed.")

    @Parameter(title: "Preset")
    var preset: PresetEntity

    @Parameter(title: "Files", supportedContentTypes: [.image, .audiovisualContent, .pdf])
    var files: [IntentFile]

    static var parameterSummary: some ParameterSummary {
        Summary("Apply \(\.$preset) to \(\.$files)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let model = try runningModel()
        guard let saved = model.presets.first(where: { $0.id == preset.id }) else { throw IntentFailure.presetMissing }
        if let reason = model.transcriptionUnavailable, saved.steps.contains(where: { if case .transcribe = $0 { true } else { false } }) {
            throw AppModel.JobFailed(title: saved.name, message: reason.localizedDescription)
        }
        let urls = files.compactMap(\.fileURL)
        guard urls.count == files.count else { throw IntentFailure.notOnDisk }
        let jobs = model.apply(saved, to: urls, background: true)
        guard !jobs.isEmpty else { throw IntentFailure.presetDoesntFit }
        return .result(value: try await model.chainOutputs(of: jobs).map { IntentFile(fileURL: $0) })
    }
}

struct PresetEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Preset"
    static let defaultQuery = PresetQuery()

    let id: UUID
    let name: String
    let summary: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(summary)")
    }
}

struct PresetQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [PresetEntity] {
        try Self.all().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [PresetEntity] {
        try Self.all()
    }

    @MainActor
    private static func all() throws -> [PresetEntity] {
        try runningModel().presets.map { PresetEntity(id: $0.id, name: $0.name, summary: $0.summary) }
    }
}

@MainActor
private func run(_ files: [IntentFile], transcribe: Bool) async throws -> [IntentFile] {
    let model = try runningModel()
    let urls = files.compactMap(\.fileURL)
    guard urls.count == files.count else { throw IntentFailure.notOnDisk }
    let jobs = model.startQuickJobs(urls, transcribe: transcribe)
    guard !jobs.isEmpty else { throw transcribe ? IntentFailure.noMedia : IntentFailure.nothingToConvert }
    return try await model.outputs(of: jobs).map { IntentFile(fileURL: $0) }
}

@MainActor
private func runningModel() throws -> AppModel {
    guard let model = (NSApp.delegate as? AppDelegate)?.model else { throw IntentFailure.notRunning }
    return model
}

enum IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    case notRunning, notOnDisk, nothingToConvert, noMedia, notALink, presetMissing, presetDoesntFit

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notRunning: "Nokren couldn't start."
        case .notOnDisk: "Nokren works with files on disk; save the input to a file first."
        case .nothingToConvert: "None of these files is an image, audio, video or PDF."
        case .noMedia: "None of these files is audio or video."
        case .notALink: "That isn't a web link."
        case .presetMissing: "That preset no longer exists in Nokren."
        case .presetDoesntFit: "None of these files fits the preset's first step."
        }
    }
}

struct NokrenShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CleanLinkIntent(), phrases: ["Clean a link with \(.applicationName)"], shortTitle: "Clean Link", systemImageName: "wand.and.sparkles")
        AppShortcut(intent: ConvertFilesIntent(), phrases: ["Convert files with \(.applicationName)"], shortTitle: "Convert Files", systemImageName: "arrow.triangle.2.circlepath")
        AppShortcut(intent: TranscribeIntent(), phrases: ["Transcribe with \(.applicationName)"], shortTitle: "Transcribe", systemImageName: "captions.bubble")
        AppShortcut(intent: DownloadLinkIntent(), phrases: ["Download with \(.applicationName)"], shortTitle: "Download", systemImageName: "arrow.down.circle")
    }
}
