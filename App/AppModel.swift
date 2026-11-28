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
    /// Presents the main window from outside it (menu bar, Finder services). Set by MainView on appear.
    @ObservationIgnored var openMainWindow: (() -> Void)?
    /// Jobs started from the menu bar or Finder: the user isn't looking at the table, so tell them when it's done.
    @ObservationIgnored private var backgroundJobs: Set<Job.ID> = []
    /// Last link cleaned by hand or from the clipboard, shown in the menu bar until dismissed.
    var linkCleaning: LinkCleaningNote?

    struct LinkCleaningNote: Equatable {
        var result: LinkCleaning
        /// Cleaned by the clipboard watcher rather than by a click.
        var automatic: Bool
    }
    @ObservationIgnored private let clipboardWatcher = ClipboardWatcher()

    enum ToolInstallState: Equatable {
        case idle, installing
        case failed(String)
    }

    init() {
        queue.onFinish = { [history, weak self] job in
            history.record(job)
            self?.finishBackground(job)
            self?.countForSupport(job)
            // Cache cleanup walks every package folder: never on the main thread.
            if job.spec.isDocumentConversion, let self {
                let policy = self.settings.settings.documentCache
                Task.detached(priority: .background) { DocumentCache.applyPolicy(policy) }
            }
        }
        Task.detached(priority: .background) { Downloader.removeStaleStaging() }
        let cachePolicy = settings.settings.documentCache
        Task.detached(priority: .background) { DocumentCache.applyPolicy(cachePolicy) }
        Task { await loadToolVersion() }
        clipboardWatcher.onCleaned = { [weak self] in self?.linkCleaning = LinkCleaningNote(result: $0, automatic: true) }
        updateClipboardWatcher()
        refreshSupportReminder()
    }

    // MARK: Support

    /// Where "Support Development" leads; nil when the build has no destination, and then nothing offers it.
    let supportURL = SupportDestination.url(infoValue: Bundle.main.object(forInfoDictionaryKey: "NokrenSupportURL"))
    @ObservationIgnored private let supportStore = SupportUsageStore()
    /// Due by `SupportReminderPolicy`, decided from the store at launch and when work finishes.
    private(set) var supportReminderDue = false
    /// The appearance is recorded once; the card then stays available for this launch (hidden while jobs run).
    @ObservationIgnored private var supportReminderShown = false

    /// The inline card in the sidebar: never while anything is queued or running.
    var showsSupportReminder: Bool { supportReminderDue && supportURL != nil && activeJobCount == 0 }

    /// Every surface of the app (window, menu bar, Finder, browser) runs jobs through this one queue, and a job
    /// id counts once, so an operation is never counted twice. Idle time isn't counted.
    private func countForSupport(_ job: Job) {
        guard case .succeeded = job.state else { return }
        refreshSupportReminder(recording: job.id, evaluate: activeJobCount == 0)
    }

    /// Records `operation` (if any) and decides from the usage that write returned, so the decision never
    /// runs ahead of the count it depends on.
    private func refreshSupportReminder(recording operation: UUID? = nil, evaluate: Bool = true) {
        let store = supportStore
        let decides = evaluate && supportURL != nil && !supportReminderShown
        guard operation != nil || decides else { return }
        Task {
            let usage = await Task.detached(priority: .background) {
                if let operation { store.update { $0.recordOperation(operation, at: Date()) } } else { store.load() }
            }.value
            guard decides, !supportReminderShown else { return }
            supportReminderDue = SupportReminderPolicy.standard.isDue(usage, now: Date(), isBusy: false)
        }
    }

    func supportReminderAppeared() {
        guard !supportReminderShown else { return }
        supportReminderShown = true
        supportStore.update { $0.lastShown = Date() }
    }

    func supportDevelopment() {
        guard let supportURL else { return }
        NSWorkspace.shared.open(supportURL)
        supportReminderDue = false
        supportStore.update { $0.suppressed = true }
    }

    func dismissSupportReminder(permanently: Bool) {
        supportReminderDue = false
        supportStore.update { usage in
            if permanently { usage.suppressed = true } else { usage.lastDismissed = Date() }
        }
    }

    // MARK: Links

    /// Cleans `text` and, when it is a web link, puts the result on the clipboard.
    @discardableResult
    func cleanAndCopyLink(_ text: String) -> LinkCleaning {
        let result = settings.settings.links.cleaner.clean(text)
        if result.status != .invalid { copyToClipboard(result.cleaned) }
        linkCleaning = LinkCleaningNote(result: result, automatic: false)
        return result
    }

    func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        clipboardWatcher.skipCurrentChange()
    }

    /// Call after the link settings change.
    func updateClipboardWatcher() {
        let links = settings.settings.links
        clipboardWatcher.update(enabled: links.cleansClipboard, cleaner: links.cleaner)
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
        let expanded = files.flatMap(expandFolder)
        let images = expanded.filter { InputClassifier.kind(of: $0) == .image }
        let media = expanded.filter { kind in [.video, .audio].contains(InputClassifier.kind(of: kind)) }
        let documents = expanded.filter { InputClassifier.kind(of: $0) == .document }
        if !images.isEmpty {
            if case .images(let existing) = intake {
                intake = .images(existing + images.filter { !existing.contains($0) })
            } else {
                intake = .images(images)
            }
        } else if !documents.isEmpty, media.isEmpty || documents.count >= media.count {
            if case .documents(let existing) = intake {
                intake = .documents(existing + documents.filter { !existing.contains($0) })
            } else {
                intake = .documents(documents)
            }
        } else if !media.isEmpty {
            if case .media(let existing) = intake {
                intake = .media(existing + media.filter { !existing.contains($0) })
            } else {
                intake = .media(media)
            }
        } else {
            intake = .unsupported(files)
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

    func startDownloads(_ links: [URL], wholePlaylist: Bool = false) {
        for link in links { enqueueDownload(link, wholePlaylist: wholePlaylist) }
        intake = nil
    }

    func startConversions(_ images: [URL]) {
        for image in images { enqueueConversion(image) }
        intake = nil
    }

    func startMediaJobs(_ files: [URL]) {
        let current = settings.settings
        for file in files {
            queue.enqueue(.convertMedia(MediaConversionRequest(
                source: file,
                destinationDirectory: current.mediaDestination(for: file),
                options: current.media
            )))
        }
        intake = nil
    }

    // MARK: Transcription

    struct ModelDownload {
        let id = UUID()
        var fraction: Double = 0
        var task: Task<Void, Never>?
    }

    /// In-flight model downloads by model name; jobs with a missing model are blocked at the sheet instead.
    private(set) var modelDownloads: [String: ModelDownload] = [:]
    /// Last failure per model, shown next to its Download button until the next attempt.
    private(set) var modelDownloadFailures: [String: String] = [:]

    func downloadTranscriptionModel(_ name: String) {
        guard modelDownloads[name] == nil else { return }
        modelDownloadFailures[name] = nil
        let download = ModelDownload()
        modelDownloads[name] = download
        modelDownloads[name]?.task = Task {
            do {
                _ = try await TranscriptionModel.download(name) { fraction in
                    Task { @MainActor [weak self] in
                        // A cancelled download's late callbacks must not move a newer download's bar.
                        guard self?.modelDownloads[name]?.id == download.id else { return }
                        // Hops to the main actor can arrive out of order.
                        self?.modelDownloads[name]?.fraction = max(self?.modelDownloads[name]?.fraction ?? 0, fraction)
                    }
                }
            } catch is CancellationError {
            } catch {
                modelDownloadFailures[name] = error.localizedDescription
                Notifier.notify(title: "Model download failed", body: error.localizedDescription)
            }
            if modelDownloads[name]?.id == download.id { modelDownloads[name] = nil }
        }
    }

    func cancelModelDownload(_ name: String) {
        modelDownloads[name]?.task?.cancel()
    }

    // MARK: Documents

    func startDocumentConversions(_ files: [URL]) {
        for file in files { enqueueDocument(file) }
        intake = nil
    }

    /// Finder quick action: converts with the saved document options and reports through a notification.
    func startQuickDocumentConversions(_ files: [URL]) {
        for file in files { markBackground(enqueueDocument(file)) }
    }

    @discardableResult
    private func enqueueDocument(_ file: URL) -> Job {
        let current = settings.settings
        let destination = current.documentOutputFolder ?? file.deletingLastPathComponent()
        return queue.enqueue(.convertDocument(DocumentConversionRequest(source: file, destinationDirectory: destination, options: current.document)))
    }

    func startTranscriptions(_ files: [URL]) {
        let current = settings.settings
        for file in files {
            let destination = current.transcriptionOutputFolder ?? file.deletingLastPathComponent()
            queue.enqueue(.transcribe(TranscriptionRequest(source: file, destinationDirectory: destination, options: current.transcription)))
        }
        intake = nil
    }

    @discardableResult
    private func enqueueDownload(_ link: URL, wholePlaylist: Bool = false) -> Job {
        let current = settings.settings
        var options = current.download
        options.allowPlaylist = wholePlaylist
        return queue.enqueue(.download(DownloadRequest(url: link, destination: current.downloadFolder, options: options)))
    }

    @discardableResult
    private func enqueueConversion(_ image: URL) -> Job {
        let current = settings.settings
        return queue.enqueue(.convertImage(ImageConversionRequest(
            source: image,
            destinationDirectory: current.imageDestination(for: image),
            options: current.image
        )))
    }

    // MARK: Background intake (menu bar, Finder services)

    /// Runs with the saved settings instead of the intake sheet, for surfaces with no room for options.
    /// Returns false when the text contained no usable link.
    @discardableResult
    func startQuickDownloads(_ text: String) -> Bool {
        let links = InputClassifier.links(in: text)
        guard !links.isEmpty else { return false }
        for link in links { markBackground(enqueueDownload(link)) }
        return true
    }

    /// Runs with the saved image preset and reports completion through a notification.
    /// Returns the number of images queued.
    @discardableResult
    func startQuickConversions(_ urls: [URL]) -> Int {
        let images = urls.flatMap(expandFolder).filter { InputClassifier.kind(of: $0) == .image }
        guard !images.isEmpty else { return 0 }
        for image in images { markBackground(enqueueConversion(image)) }
        return images.count
    }

    /// Why the browser bridge isn't serving, for Settings; nil when it is.
    var browserBridgeError: String? { (NSApp.delegate as? AppDelegate)?.browserBridge.startError }

    /// Browser extension jobs: saved settings, reported through a notification like Finder Services.
    func enqueueFromBrowser(_ spec: JobSpec) -> Job {
        let job = queue.enqueue(spec)
        markBackground(job)
        return job
    }

    private func markBackground(_ job: Job) {
        backgroundJobs.insert(job.id)
        Notifier.requestAuthorizationIfNeeded()
    }

    private func finishBackground(_ job: Job) {
        guard backgroundJobs.remove(job.id) != nil else { return }
        switch job.state {
        case .succeeded(let outcome):
            if case .download = job.spec {
                Notifier.notify(title: "Download finished", body: outcome.outputs.count > 1 ? "\(job.title) — \(outcome.outputs.count) files" : job.title)
            } else {
                Notifier.notify(title: "Conversion finished", body: outcome.outputs.first?.lastPathComponent ?? job.title)
            }
        case .failed(let failure):
            let title: String = if case .download = job.spec { "Download failed" } else { "Conversion failed" }
            Notifier.notify(title: title, body: failure.message)
        default:
            break
        }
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
