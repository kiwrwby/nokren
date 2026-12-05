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
    private(set) var ffmpegInstall: ToolInstallState = .idle
    /// The step Homebrew is on ("Pouring ffmpeg…"), while `ffmpegInstall` is `.installing`.
    private(set) var ffmpegInstallStep: String?
    private(set) var ytdlpVersion: String?
    @ObservationIgnored var openMainWindow: (() -> Void)?
    /// The user isn't looking at the table for these jobs, so they report through a notification.
    @ObservationIgnored private var backgroundJobs: Set<Job.ID> = []
    var linkCleaning: LinkCleaningNote?

    struct LinkCleaningNote: Equatable {
        var result: LinkCleaning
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
            self?.refreshResults([job.id])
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
        refreshResults()
        // Files change while Nokren is in the background; coming back is the moment to look again.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshResults() }
        }
    }

    // MARK: Support

    let supportURL = SupportDestination.url(infoValue: Bundle.main.object(forInfoDictionaryKey: "NokrenSupportURL"))
    @ObservationIgnored private let supportStore = SupportUsageStore()
    private(set) var supportReminderDue = false
    @ObservationIgnored private var supportReminderShown = false

    var showsSupportReminder: Bool { supportReminderDue && supportURL != nil && activeJobCount == 0 }

    /// A job id counts once, so a job seen by several surfaces is never counted twice.
    private func countForSupport(_ job: Job) {
        guard case .succeeded = job.state else { return }
        refreshSupportReminder(recording: job.id, evaluate: activeJobCount == 0)
    }

    /// Decides from the usage the write returned, so the decision never runs ahead of the count.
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

    func updateClipboardWatcher() {
        let links = settings.settings.links
        clipboardWatcher.update(enabled: links.cleansClipboard, cleaner: links.cleaner)
    }

    // MARK: Intake

    /// Files opened one by one from Finder accumulate into one batch.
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
            if case .media(let existing, let mode) = intake {
                intake = .media(existing + media.filter { !existing.contains($0) }, mode: mode)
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
            )), origin: origin(of: file))
        }
        intake = nil
    }

    // MARK: Transcription

    struct ModelDownload {
        let id = UUID()
        var fraction: Double = 0
        var task: Task<Void, Never>?
    }

    private(set) var modelDownloads: [String: ModelDownload] = [:]
    private(set) var modelDownloadFailures: [String: String] = [:]

    /// Bumped after anything changes the model store, so views that list installed models look again.
    private(set) var modelStoreRevision = 0
    private(set) var modelImportFailure: String?
    private(set) var isImportingModel = false

    func deleteTranscriptionModel(_ name: String) {
        do {
            try name == SpeakerModel.name ? SpeakerModel.delete() : TranscriptionModel.delete(name)
        } catch {
            modelDownloadFailures[name] = error.localizedDescription
        }
        modelStoreRevision += 1
    }

    func importTranscriptionModel(from folder: URL) {
        guard !isImportingModel else { return }
        isImportingModel = true
        modelImportFailure = nil
        Task {
            do {
                try await TranscriptionModel.importModel(from: folder)
            } catch {
                modelImportFailure = error.localizedDescription
            }
            isImportingModel = false
            modelStoreRevision += 1
        }
    }

    /// A catalog model by name, or the speaker model (`SpeakerModel.name`): one list of downloads for the model store.
    func downloadTranscriptionModel(_ name: String) {
        if name == SpeakerModel.name {
            download(name) { try await SpeakerModel.download(progress: $0) }
        } else if let source = try? TranscriptionModel.Source.catalog(name) {
            downloadTranscriptionModel(source)
        }
    }

    func downloadTranscriptionModel(_ source: TranscriptionModel.Source) {
        download(source.name) { try await TranscriptionModel.download(source, progress: $0) }
    }

    private func download(_ name: String, _ fetch: @escaping (@escaping @Sendable (Double) -> Void) async throws -> URL) {
        guard modelDownloads[name] == nil else { return }
        modelDownloadFailures[name] = nil
        let download = ModelDownload()
        modelDownloads[name] = download
        modelDownloads[name]?.task = Task {
            do {
                _ = try await fetch { fraction in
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
                Notifier.notify(title: String(localized: "Model download failed"), body: error.localizedDescription)
            }
            if modelDownloads[name]?.id == download.id { modelDownloads[name] = nil }
            modelStoreRevision += 1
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

    @discardableResult
    private func enqueueDocument(_ file: URL) -> Job {
        let current = settings.settings
        let destination = current.documentOutputFolder ?? file.deletingLastPathComponent()
        return queue.enqueue(.convertDocument(DocumentConversionRequest(source: file, destinationDirectory: destination, options: current.document)),
                             origin: origin(of: file))
    }

    /// Speaker names belong to these recordings only, so they come with the call instead of the saved options.
    func startTranscriptions(_ files: [URL], speakerNames: [String] = []) {
        let current = settings.settings
        var options = current.transcription
        options.speakerNames = options.identifiesSpeakers ? speakerNames : []
        for file in files {
            let destination = current.transcriptionOutputFolder ?? file.deletingLastPathComponent()
            queue.enqueue(.transcribe(TranscriptionRequest(source: file, destinationDirectory: destination, options: options)),
                          origin: origin(of: file))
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
        )), origin: origin(of: image))
    }

    // MARK: Background intake (menu bar, Finder services)

    @discardableResult
    func startQuickDownloads(_ text: String) -> [Job] {
        let jobs = InputClassifier.links(in: text).map { enqueueDownload($0) }
        jobs.forEach(markBackground)
        return jobs
    }

    @discardableResult
    func startQuickConversions(_ urls: [URL]) -> Int {
        let images = urls.flatMap(expandFolder).filter { InputClassifier.kind(of: $0) == .image }
        guard !images.isEmpty else { return 0 }
        for image in images { markBackground(enqueueConversion(image)) }
        return images.count
    }

    /// Finder services and Shortcuts: each file goes to its own engine with the saved settings. Media is converted,
    /// or transcribed when `transcribe` is set; files Nokren can't handle are skipped.
    @discardableResult
    func startQuickJobs(_ urls: [URL], transcribe: Bool = false) -> [Job] {
        let current = settings.settings
        let jobs: [Job] = urls.flatMap(expandFolder).compactMap { file in
            switch InputClassifier.kind(of: file) {
            case .image where !transcribe:
                return enqueueConversion(file)
            case .document where !transcribe:
                return enqueueDocument(file)
            case .video, .audio:
                if transcribe {
                    let destination = current.transcriptionOutputFolder ?? file.deletingLastPathComponent()
                    return queue.enqueue(.transcribe(TranscriptionRequest(source: file, destinationDirectory: destination, options: current.transcription)),
                                         origin: origin(of: file))
                }
                return queue.enqueue(.convertMedia(MediaConversionRequest(source: file, destinationDirectory: current.mediaDestination(for: file),
                                                                          options: current.media)), origin: origin(of: file))
            default:
                return nil
            }
        }
        jobs.forEach(markBackground)
        return jobs
    }

    /// The outputs of `jobs` once all have finished; cancelling the caller cancels them.
    func outputs(of jobs: [Job]) async throws -> [URL] {
        try await withTaskCancellationHandler {
            for job in jobs { await queue.finished(job) }
            try Task.checkCancellation()
            return try jobs.flatMap { job -> [URL] in
                switch job.state {
                case .succeeded(let outcome): return outcome.outputs
                case .failed(let failure): throw JobFailed(title: job.title, message: failure.message)
                default: throw CancellationError()
                }
            }
        } onCancel: {
            Task { @MainActor in jobs.forEach(self.queue.cancel) }
        }
    }

    struct JobFailed: LocalizedError {
        let title: String
        let message: String
        var errorDescription: String? { "\(title): \(message)" }
    }

    var browserBridgeError: String? { (NSApp.delegate as? AppDelegate)?.browserBridge.startError }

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
                Notifier.notify(title: String(localized: "Download finished"),
                                body: outcome.outputs.count > 1 ? String(localized: "\(job.title) — \(outcome.outputs.count) files") : job.title)
            } else {
                Notifier.notify(title: String(localized: "Conversion finished"), body: outcome.outputs.first?.lastPathComponent ?? job.title)
            }
        case .failed(let failure):
            let title = if case .download = job.spec { String(localized: "Download failed") } else { String(localized: "Conversion failed") }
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

    var transfers: [Transfer] {
        let live = queue.jobs.reversed().map { Transfer(job: $0, files: results[$0.id]) }
        let liveIDs = Set(live.map(\.id))
        return live + history.entries.filter { !liveIDs.contains($0.id) }.map { Transfer(entry: $0, files: results[$0.id]) }
    }

    func transfers(_ ids: Set<Transfer.ID>) -> [Transfer] {
        transfers.filter { ids.contains($0.id) }
    }

    var totalSpeed: Double {
        queue.jobs.reduce(0) { total, job in
            if case .running(let progress) = job.state { total + (progress.bytesPerSecond ?? 0) } else { total }
        }
    }

    func cancel(_ ids: Set<Transfer.ID>) {
        queue.jobs.filter { ids.contains($0.id) }.forEach(queue.cancel)
    }

    func retry(_ ids: Set<Transfer.ID>) {
        for transfer in transfers(ids) where transfer.status == .failed || transfer.status == .cancelled {
            if let job = queue.jobs.first(where: { $0.id == transfer.id }) {
                queue.retry(job)
            } else {
                queue.enqueue(transfer.spec, origin: transfer.origin)
            }
        }
    }

    /// Files on disk are never touched.
    func remove(_ ids: Set<Transfer.ID>) {
        queue.remove(ids)
        history.remove(ids)
    }

    // MARK: Results

    /// A job without an entry hasn't been checked yet.
    private(set) var results: [Transfer.ID: [ResultFile]] = [:]
    /// An older check that finishes later is dropped.
    @ObservationIgnored private var resultChecks: [Transfer.ID: Int] = [:]
    @ObservationIgnored private var resultCheckCounter = 0
    var resultProblem: String?
    var quickLookURL: URL?
    var quickLookItems: [URL] = []

    private func recordedOutputs(_ ids: Set<Transfer.ID>?) -> [(Transfer.ID, [URL], [Data])] {
        var seen = Set<Transfer.ID>()
        var targets: [(Transfer.ID, [URL], [Data])] = []
        let bookmarks = Dictionary(history.entries.map { ($0.id, $0.bookmarks ?? []) }, uniquingKeysWith: { first, _ in first })
        for job in queue.jobs {
            guard case .succeeded(let outcome) = job.state, ids?.contains(job.id) ?? true, seen.insert(job.id).inserted else { continue }
            targets.append((job.id, outcome.outputs, bookmarks[job.id] ?? []))
        }
        for entry in history.entries where entry.failure == nil && (ids?.contains(entry.id) ?? true) && seen.insert(entry.id).inserted {
            targets.append((entry.id, entry.outputs, entry.bookmarks ?? []))
        }
        return targets
    }

    func refreshResults(_ ids: Set<Transfer.ID>? = nil) {
        let targets = recordedOutputs(ids)
        guard !targets.isEmpty else { return }
        resultCheckCounter += 1
        let check = resultCheckCounter
        for target in targets { resultChecks[target.0] = check }
        Task {
            let checked = await Task.detached(priority: .utility) {
                targets.map { id, outputs, bookmarks in
                    (id, outputs.enumerated().map { index, url in
                        ResultFile.inspect(url, bookmark: index < bookmarks.count ? bookmarks[index] : nil)
                    })
                }
            }.value
            for (id, files) in checked where resultChecks[id] == check && results[id] != files {
                results[id] = files
            }
        }
    }

    func resultFiles(_ ids: Set<Transfer.ID>) -> [ResultFile] {
        transfers(ids).filter { $0.status == .done }.flatMap { transfer in
            transfer.files ?? inspectNow(transfer.id)
        }
    }

    private func inspectNow(_ id: Transfer.ID) -> [ResultFile] {
        guard let (_, outputs, bookmarks) = recordedOutputs([id]).first else { return [] }
        // Called from menus while SwiftUI builds them: the cache is filled asynchronously, never during the update.
        refreshResults([id])
        return outputs.enumerated().map { ResultFile.inspect($1, bookmark: $0 < bookmarks.count ? bookmarks[$0] : nil) }
    }

    func origin(of file: URL) -> Transfer.ID? {
        let target = file.standardizedFileURL
        for job in queue.jobs.reversed() {
            if case .succeeded(let outcome) = job.state, outcome.outputs.contains(where: { $0.standardizedFileURL == target }) { return job.id }
        }
        if let entry = history.entries.first(where: { $0.outputs.contains { $0.standardizedFileURL == target } }) { return entry.id }
        return results.first { $0.value.contains { $0.url.standardizedFileURL == target } }?.key
    }

    func revealOutputs(_ ids: Set<Transfer.ID>) {
        reveal(resultFiles(ids))
    }

    func openOutputs(_ ids: Set<Transfer.ID>) {
        let done = transfers(ids).filter { $0.status == .done && !$0.outputs.isEmpty }
        guard !done.isEmpty else { return }
        open(done.compactMap { transfer in
            let files = transfer.files ?? inspectNow(transfer.id)
            return files.first(where: \.isUsable) ?? files.first
        })
    }

    /// Re-checks right before acting: the cached state can be seconds old.
    private func usable(_ files: [ResultFile]) -> [URL] {
        var urls: [URL] = []
        var missing: [ResultFile] = []
        for file in files {
            let current = ResultFile.availability(ofPath: file.url.path)
            if current == .available { urls.append(file.url) } else { missing.append(file) }
        }
        if let first = missing.first {
            resultProblem = missing.count == 1 ? Self.describe(first) : String(localized: "\(missing.count) files are no longer available. \(Self.describe(first))")
            refreshResults()
        }
        return urls
    }

    static func describe(_ file: ResultFile) -> String {
        let name = file.recorded.lastPathComponent
        switch ResultFile.availability(ofPath: file.url.path) {
        case .available, .moved: return String(localized: "“\(name)” is available.")
        case .missing: return String(localized: "“\(name)” is no longer at \(file.recorded.deletingLastPathComponent().path). It was moved, renamed or deleted.")
        case .volumeUnavailable(let volume): return String(localized: "“\(name)” is on “\(volume)”, which isn't connected.")
        case .noPermission: return String(localized: "Nokren doesn't have permission to read “\(name)”.")
        }
    }

    func open(_ files: [ResultFile]) {
        for url in usable(files) {
            NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                guard let error else { return }
                Task { @MainActor [weak self] in
                    self?.resultProblem = String(localized: "Couldn't open “\(url.lastPathComponent)”: \(error.localizedDescription)")
                }
            }
        }
    }

    func open(_ urls: [URL]) {
        urls.forEach { NSWorkspace.shared.open($0) }
    }

    func reveal(_ files: [ResultFile]) {
        let urls = usable(files)
        if !urls.isEmpty { reveal(urls) }
    }

    func reveal(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    /// Quick Look shows an Agent-Ready package through its `document.md`; a folder alone previews as an icon.
    static func previewURL(_ file: ResultFile) -> URL {
        file.kind == .documentPackage ? file.url.appending(path: "document.md") : file.url
    }

    func quickLook(_ files: [ResultFile]) {
        let items = files.filter(\.isUsable).map(Self.previewURL)
        guard !items.isEmpty else {
            if let first = files.first { resultProblem = Self.describe(first) }
            return
        }
        quickLookItems = items
        quickLookURL = items[0]
    }

    func toggleQuickLook(_ ids: Set<Transfer.ID>) {
        if quickLookURL != nil {
            quickLookURL = nil
        } else {
            quickLook(resultFiles(ids))
        }
    }

    func copyFiles(_ files: [ResultFile]) {
        let urls = usable(files)
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls.map { $0 as NSURL })
        clipboardWatcher.skipCurrentChange()
    }

    func copyPaths(_ files: [ResultFile]) {
        copyToClipboard(files.map(\.url.path).joined(separator: "\n"))
    }

    func process(_ operation: ResultOperation, _ inputs: [URL]) {
        guard !inputs.isEmpty else { return }
        switch operation {
        case .convertImage: intake = .images(inputs)
        case .extractAudio: intake = .media(inputs, mode: .audio)
        case .convertVideo: intake = .media(inputs, mode: .video)
        case .transcribe: intake = .media(inputs, mode: .transcribe)
        case .convertToMarkdown: intake = .documents(inputs)
        }
        openMainWindow?()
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

    /// `brew install ffmpeg` in the background; the toolchain is looked up again when it ends, so no relaunch is needed.
    func installFFmpeg() {
        guard ffmpegInstall != .installing else { return }
        ffmpegInstall = .installing
        ffmpegInstallStep = nil
        Task {
            do {
                try await Toolchain.installWithHomebrew("ffmpeg") { step in
                    Task { @MainActor [weak self] in
                        if self?.ffmpegInstall == .installing { self?.ffmpegInstallStep = step }
                    }
                }
                ffmpegInstall = .idle
            } catch {
                ffmpegInstall = .failed(error.localizedDescription)
            }
            ffmpegInstallStep = nil
            refreshToolchain()
        }
    }

    var activeJobCount: Int {
        queue.jobs.count { !$0.state.isFinished }
    }
}
