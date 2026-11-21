import AppKit
import NokrenCore
import Observation

@MainActor
@Observable
final class AppModel {
    let settings = SettingsStore()
    let history = HistoryStore()
    let queue = JobQueue()

    var intake: Intake?
    private(set) var toolchain = Toolchain.discover()
    private(set) var toolInstall: ToolInstallState = .idle
    private(set) var ytdlpVersion: String?

    enum ToolInstallState: Equatable {
        case idle, installing
        case failed(String)
    }

    init() {
        queue.onFinish = { [history] job in
            history.record(job)
        }
        Task.detached(priority: .background) { Downloader.removeStaleStaging() }
        Task { await loadToolVersion() }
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

    func loadToolVersion() async {
        refreshToolchain()
        guard let ytdlp = toolchain.ytdlp else {
            ytdlpVersion = nil
            return
        }
        ytdlpVersion = try? await YTDLPInstaller.installedVersion(of: ytdlp)
    }

    func chooseInputs() {
        receive(Panels.chooseInputs())
    }

    func dismissIntake() {
        intake = nil
    }

    func addLink() {
        if intake == nil { intake = .links([]) }
    }

    // MARK: Transfers

    /// Live jobs first (newest on top), then history that isn't already shown as a live job.
    var transfers: [Transfer] {
        let live = queue.jobs.reversed().map(Transfer.init(job:))
        let liveIDs = Set(live.map(\.id))
        return live + history.entries.filter { !liveIDs.contains($0.id) }.map(Transfer.init(entry:))
    }

    func transfers(_ ids: Set<Transfer.ID>) -> [Transfer] {
        transfers.filter { ids.contains($0.id) }
    }

    /// Sum of all running download speeds, for the status bar.
    var totalSpeed: Double {
        queue.jobs.reduce(0) { total, job in
            if case .running(let progress) = job.state { total + (progress.bytesPerSecond ?? 0) } else { total }
        }
    }

    func cancel(_ ids: Set<Transfer.ID>) {
        queue.jobs.filter { ids.contains($0.id) }.forEach(queue.cancel)
    }

    /// Live jobs restart in place; finished ones from history are queued again as new jobs.
    func retry(_ ids: Set<Transfer.ID>) {
        for transfer in transfers(ids) where transfer.status == .failed || transfer.status == .cancelled {
            if let job = queue.jobs.first(where: { $0.id == transfer.id }) {
                queue.retry(job)
            } else {
                queue.enqueue(transfer.spec)
            }
        }
    }

    /// Removes rows from the list. Files on disk are never touched.
    func remove(_ ids: Set<Transfer.ID>) {
        queue.remove(ids)
        history.remove(ids)
    }

    func revealOutputs(_ ids: Set<Transfer.ID>) {
        let urls = transfers(ids).flatMap(\.outputs).filter { FileManager.default.fileExists(atPath: $0.path) }
        if !urls.isEmpty { reveal(urls) }
    }

    func openOutputs(_ ids: Set<Transfer.ID>) {
        open(transfers(ids).compactMap { $0.outputs.first }.filter { FileManager.default.fileExists(atPath: $0.path) })
    }

    func open(_ urls: [URL]) {
        urls.forEach { NSWorkspace.shared.open($0) }
    }

    func reveal(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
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
            await loadToolVersion()
        }
    }

    var activeJobCount: Int {
        queue.jobs.count { !$0.state.isFinished }
    }
}
