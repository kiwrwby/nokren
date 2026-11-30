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
    case notRunning, notOnDisk, nothingToConvert, noMedia, notALink

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notRunning: "Nokren couldn't start."
        case .notOnDisk: "Nokren works with files on disk; save the input to a file first."
        case .nothingToConvert: "None of these files is an image, audio, video or PDF."
        case .noMedia: "None of these files is audio or video."
        case .notALink: "That isn't a web link."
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
