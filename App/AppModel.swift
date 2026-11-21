import AppKit
import NokrenCore
import Observation

/// What the user just handed over, waiting for them to pick an action.
enum Intake: Equatable {
    case links([URL])
    case images([URL])
    case unsupported([URL])
}

@MainActor
@Observable
final class AppModel {
    let settings = SettingsStore()
    let history = HistoryStore()
    let queue = JobQueue()

    var intake: Intake?
    private(set) var toolchain = Toolchain.discover()
    private(set) var toolInstall: ToolInstallState = .idle

    enum ToolInstallState: Equatable {
        case idle, installing
        case failed(String)
    }

    init() {
        queue.onFinish = { [history] job in
            history.record(job)
        }
        Task.detached(priority: .background) { Downloader.removeStaleStaging() }
    }

    // MARK: Intake

    /// Accepts dropped/opened/pasted URLs. Files opened one by one from Finder accumulate into one batch.
    func receive(_ urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        let links = InputClassifier.links(in: urls.filter { !$0.isFileURL }.map(\.absoluteString).joined(separator: " "))
        if !links.isEmpty {
            if case .links(let existing) = intake {
                intake = .links(existing + links.filter { !existing.contains($0) })
            } else {
                intake = .links(links)
            }
            return
        }
        guard !files.isEmpty else { return }
        let images = files.flatMap(expandFolder).filter { InputClassifier.kind(of: $0) == .image }
        if images.isEmpty {
            intake = .unsupported(files)
        } else if case .images(let existing) = intake {
            intake = .images(existing + images.filter { !existing.contains($0) })
        } else {
            intake = .images(images)
        }
    }

    func receive(text: String) {
        let links = InputClassifier.links(in: text)
        if !links.isEmpty { receive(links) }
    }

    func pasteFromClipboard() {
        let board = NSPasteboard.general
        if let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
            receive(files)
        } else if let text = board.string(forType: .string) {
            receive(text: text)
        }
    }

    /// One level deep: dropping a folder of photos is common, recursing into a whole disk is not.
    private func expandFolder(_ url: URL) -> [URL] {
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return [url] }
        let children = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentTypeKey], options: [.skipsHiddenFiles])) ?? []
        return children.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    // MARK: Actions

    func startDownloads(_ links: [URL]) {
        let current = settings.settings
        for link in links {
            queue.enqueue(.download(DownloadRequest(url: link, destination: current.downloadFolder, options: current.download)))
        }
        intake = nil
    }

    func startConversions(_ images: [URL]) {
        let current = settings.settings
        for image in images {
            queue.enqueue(.convertImage(ImageConversionRequest(
                source: image,
                destinationDirectory: current.imageDestination(for: image),
                options: current.image
            )))
        }
        intake = nil
    }

    func refreshToolchain() {
        toolchain = Toolchain.discover()
    }

    func installYTDLP() {
        guard toolInstall != .installing else { return }
        toolInstall = .installing
        Task {
            do {
                try await YTDLPInstaller.install()
                toolInstall = .idle
            } catch {
                toolInstall = .failed(error.localizedDescription)
            }
            refreshToolchain()
        }
    }

    var activeJobCount: Int {
        queue.jobs.count { !$0.state.isFinished }
    }
}
