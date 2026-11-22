import AppKit
import NokrenBridge
import NokrenCore

/// The app's side of the browser extension: serves `BridgeServer` requests with the same engines,
/// settings and queue as every other surface. Jobs started here show in the transfer table and
/// notify like Finder Services jobs. See docs/browser-extension.md.
@MainActor
final class BrowserBridge {
    static let helperName = "nokren-browser-host"
    static var helperURL: URL { Bundle.main.bundleURL.appending(path: "Contents/Helpers/\(helperName)") }
    /// The host's code signing identifier (the tool target's bundle id).
    static let helperIdentifier = "app.nokren.browser-host"

    private let model: AppModel
    private var server: BridgeServer?
    private let receiver = Receiver()
    /// Jobs created over the bridge, oldest first. Only these can be listed, cancelled or opened.
    private var jobIDs: [Job.ID] = []
    private var uploads: [UUID: Upload] = [:]
    private var subscribers: [ObjectIdentifier: BridgeConnection] = [:]
    /// Upload staging folders to remove when their job ends.
    private var staging: [Job.ID: URL] = [:]
    private var lastEvent: [Job.ID: Date] = [:]
    private var pendingEvent: Set<Job.ID> = []

    private(set) var startError: String?

    private struct Upload {
        let folder: URL
        let file: URL
        let handle: FileHandle
        let expected: Int
        var received = 0
        let connection: ObjectIdentifier
    }

    init(model: AppModel) {
        self.model = model
        receiver.bridge = self
    }

    /// Follows the setting: serving and registered, or stopped with this copy's registration removed.
    func apply(enabled: Bool) {
        if enabled {
            if server == nil { start() }
            registerIfNeeded()
        } else {
            stop()
            BridgeManifests.uninstall(host: Self.helperURL)
        }
    }

    /// Keeps the browsers pointed at a helper that exists: rebuilt, updated or moved copies fix
    /// themselves at launch. Another working copy's registration is left for "Use This Copy".
    private func registerIfNeeded() {
        guard startError == nil else { return }
        guard !BridgeManifests.isTranslocated(Self.helperURL) else {
            startError = "Move Nokren to the Applications folder to use the browser extension."
            return
        }
        do {
            try BridgeManifests.repair(host: Self.helperURL)
        } catch {
            startError = "Couldn't register with the browsers: \(error.localizedDescription)"
        }
    }

    /// Starts listening when the bundled host can be pinned; without a pinnable host nobody could
    /// be authorized, so the bridge stays off (fail closed).
    func start() {
        startError = nil
        let team = BridgeHostRequirement.ownTeamIdentifier()
        guard let requirement = BridgeHostRequirement.forHost(at: Self.helperURL, identifier: Self.helperIdentifier, teamIdentifier: team) else {
            startError = "The browser helper is missing or its signature is invalid."
            return
        }
        let server = BridgeServer(authorize: { $0.satisfies(requirement) }, handler: receiver)
        do {
            try server.start()
            self.server = server
            WebDocumentFetcher.removeStaleStaging()
        } catch {
            startError = "The browser bridge couldn't start: \(error)."
        }
    }

    func stop() {
        server?.stop()
        server = nil
        startError = nil
    }

    // MARK: Requests

    /// Off the main actor: DNS checks block, and they come before anything is queued.
    final class Receiver: BridgeHandler, @unchecked Sendable {
        weak var bridge: BrowserBridge?

        func handle(_ request: BridgeRequest, from connection: BridgeConnection) async -> Result<BridgeResult, BridgeError> {
            switch request.operation {
            case .download(let url, _), .convertDocument(let url):
                do { try await BridgeURLPolicy.checkResolvedHost(of: url) } catch { return .failure(error) }
            default:
                break
            }
            guard let bridge = await MainActor.run(body: { self.bridge }) else {
                return .failure(BridgeError(.appUnavailable, "Nokren is quitting."))
            }
            return await bridge.handle(request.operation, from: connection)
        }

        func connectionClosed(_ connection: BridgeConnection) {
            Task { @MainActor [weak bridge] in bridge?.closed(connection) }
        }
    }

    private func handle(_ operation: BridgeOperation, from connection: BridgeConnection) -> Result<BridgeResult, BridgeError> {
        let settings = model.settings.settings
        let documents = settings.documentOutputFolder ?? settings.downloadFolder
        switch operation {
        case .hello:
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            return .success(.hello(app: version, version: Bridge.version))

        case .cleanLinks(let links, let copy):
            let cleaner = settings.links.cleaner
            let results = links.map { link in
                let cleaned = cleaner.clean(link)
                return BridgeCleanedLink(input: link, cleaned: cleaned.cleaned, status: cleaned.status.rawValue)
            }
            let usable = results.filter { $0.status != "invalid" }.map(\.cleaned)
            guard !usable.isEmpty else { return .failure(BridgeError(.badRequest, "No web links to clean.")) }
            if copy { model.copyToClipboard(usable.joined(separator: "\n")) }
            return .success(.cleaned(results))

        case .download(let url, let audio):
            var options = settings.download
            if audio { options.mode = .audio }
            return .success(.job(track(model.enqueueFromBrowser(.download(DownloadRequest(url: url, destination: settings.downloadFolder, options: options, fromBrowser: true))))))

        case .saveArticle(let url, let title, let html):
            do {
                let folder = try Self.makeStaging()
                let file = folder.appending(path: "page.html")
                try Data(html.utf8).write(to: file, options: .withoutOverwriting)
                let job = model.enqueueFromBrowser(.convertArticle(ArticleConversionRequest(source: file, pageURL: url, title: title, destinationDirectory: documents)))
                staging[job.id] = folder
                return .success(.job(track(job)))
            } catch {
                return .failure(BridgeError(.failed, "Couldn't stage the page."))
            }

        case .convertDocument(let url):
            return .success(.job(track(model.enqueueFromBrowser(.fetchDocument(WebDocumentRequest(url: url, destinationDirectory: documents, options: settings.document))))))

        case .beginUpload(let name, let bytes, let source):
            guard uploads.count < 2 else { return .failure(BridgeError(.notAllowed, "Two PDFs are already being sent; wait for one to finish.")) }
            do {
                let folder = try Self.makeStaging()
                let file = folder.appending(path: Self.uploadName(name, source: source))
                guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let id = UUID()
                uploads[id] = Upload(folder: folder, file: file, handle: try FileHandle(forWritingTo: file), expected: bytes, connection: ObjectIdentifier(connection))
                return .success(.upload(id))
            } catch {
                return .failure(BridgeError(.failed, "Couldn't stage the PDF."))
            }

        case .uploadChunk(let id, let offset, let data):
            guard var upload = uploads[id], upload.connection == ObjectIdentifier(connection) else {
                return .failure(BridgeError(.notFound, "No such upload."))
            }
            guard offset == upload.received, upload.received + data.count <= upload.expected else {
                discard(id)
                return .failure(BridgeError(.badRequest, "Chunks must arrive in order and stay within the announced size."))
            }
            if upload.received == 0, !WebDocumentFetcher.looksLikePDF(data) {
                discard(id)
                return .failure(BridgeError(.badRequest, "That isn't a PDF."))
            }
            do {
                try upload.handle.write(contentsOf: data)
            } catch {
                discard(id)
                return .failure(BridgeError(.failed, "Couldn't stage the PDF."))
            }
            upload.received += data.count
            uploads[id] = upload
            return .success(.done)

        case .finishUpload(let id):
            guard let upload = uploads.removeValue(forKey: id), upload.connection == ObjectIdentifier(connection) else {
                return .failure(BridgeError(.notFound, "No such upload."))
            }
            try? upload.handle.close()
            guard upload.received == upload.expected else {
                try? FileManager.default.removeItem(at: upload.folder)
                return .failure(BridgeError(.badRequest, "The PDF arrived incomplete."))
            }
            let job = model.enqueueFromBrowser(.convertDocument(DocumentConversionRequest(source: upload.file, destinationDirectory: documents, options: settings.document)))
            staging[job.id] = upload.folder
            return .success(.job(track(job)))

        case .listJobs:
            return .success(.jobs(currentJobs().map(Self.describe)))

        case .subscribe:
            subscribers[ObjectIdentifier(connection)] = connection
            return .success(.done)

        case .cancelJob(let id), .revealJob(let id), .openJob(let id):
            guard jobIDs.contains(id), let job = model.queue.jobs.first(where: { $0.id == id }) else {
                return .failure(BridgeError(.notFound, "That job isn't one the browser started, or it was cleared."))
            }
            switch operation {
            case .cancelJob:
                model.queue.cancel(job)
            default:
                guard case .succeeded(let outcome) = job.state else { return .failure(BridgeError(.notAllowed, "The job hasn't finished.")) }
                let existing = outcome.outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
                guard let first = existing.first else { return .failure(BridgeError(.notFound, "The result was moved or deleted.")) }
                // Only what a download or conversion is meant to produce is opened; anything else is
                // shown in Finder, so a page can't get an arbitrary file type launched.
                if case .openJob = operation, Self.opensDirectly(first) { model.open([first]) } else { model.reveal(existing) }
            }
            return .success(.done)
        }
    }

    private func closed(_ connection: BridgeConnection) {
        let key = ObjectIdentifier(connection)
        subscribers[key] = nil
        for (id, upload) in uploads where upload.connection == key { discard(id) }
    }

    private func discard(_ upload: UUID) {
        guard let removed = uploads.removeValue(forKey: upload) else { return }
        try? removed.handle.close()
        try? FileManager.default.removeItem(at: removed.folder)
    }

    // MARK: Jobs and events

    private func track(_ job: Job) -> BridgeJob {
        jobIDs.append(job.id)
        if jobIDs.count > 30 { jobIDs.removeFirst(jobIDs.count - 30) }
        observe(job)
        return Self.describe(job)
    }

    private func currentJobs() -> [Job] {
        let live = Dictionary(uniqueKeysWithValues: model.queue.jobs.map { ($0.id, $0) })
        jobIDs.removeAll { live[$0] == nil }
        return jobIDs.reversed().compactMap { live[$0] }
    }

    /// One observation per state change, re-armed after each; progress is sent at most four times a
    /// second, terminal states at once.
    private func observe(_ job: Job) {
        withObservationTracking {
            _ = job.state
            _ = job.title
        } onChange: { [weak self, weak job] in
            Task { @MainActor in
                guard let self, let job else { return }
                self.changed(job)
                if !job.state.isFinished { self.observe(job) }
            }
        }
    }

    private func changed(_ job: Job) {
        if job.state.isFinished, let folder = staging.removeValue(forKey: job.id) {
            try? FileManager.default.removeItem(at: folder)
        }
        let now = Date()
        if job.state.isFinished || now.timeIntervalSince(lastEvent[job.id] ?? .distantPast) >= 0.25 {
            publish(job)
        } else if pendingEvent.insert(job.id).inserted {
            Task { @MainActor [weak self, weak job] in
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, let job else { return }
                self.pendingEvent.remove(job.id)
                self.publish(job)
            }
        }
    }

    private func publish(_ job: Job) {
        lastEvent[job.id] = job.state.isFinished ? nil : Date()
        guard !subscribers.isEmpty else { return }
        let event = BridgeReply.event(Self.describe(job))
        for (key, connection) in subscribers where !connection.send(event) { subscribers[key] = nil }
    }

    static func describe(_ job: Job) -> BridgeJob {
        let kind: BridgeJob.Kind = switch job.spec {
        case .download: .download
        case .convertArticle: .article
        case .convertDocument, .fetchDocument: .document
        default: .other
        }
        var described = BridgeJob(id: job.id, kind: kind, title: job.title, state: .queued)
        switch job.state {
        case .queued:
            break
        case .running(let progress):
            described.state = .running
            described.fraction = progress.fraction
            described.phase = progress.phase
        case .succeeded(let outcome):
            described.state = .succeeded
            described.output = outcome.outputs.first?.lastPathComponent
            described.outputs = outcome.outputs.count
            described.message = outcome.notes.first
        case .failed(let failure):
            described.state = .failed
            described.message = failure.message
        case .cancelled:
            described.state = .cancelled
        }
        return described
    }

    static let openable: Set<String> = ["md", "pdf", "mp4", "m4v", "mov", "webm", "mkv", "m4a", "mp3", "opus", "ogg", "flac", "wav", "aac", "srt", "vtt"]

    static func opensDirectly(_ url: URL) -> Bool {
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        return isFolder || openable.contains(url.pathExtension.lowercased())
    }

    // MARK: Staging

    private static func makeStaging() throws -> URL {
        let folder = WebDocumentFetcher.stagingRoot.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }

    /// The browser's file name if it is a usable PDF name, else one from the URL. Never a path.
    static func uploadName(_ name: String, source: URL) -> String {
        var base = (name as NSString).lastPathComponent
        base = base.replacing(/[\/:\\\u{0}-\u{1F}]/, with: " ").trimmingCharacters(in: .whitespaces)
        while let first = base.first, first == "." || first.isWhitespace { base.removeFirst() }
        if base.lowercased().hasSuffix(".pdf") { base = String(base.dropLast(4)) }
        if base.isEmpty { return WebDocumentFetcher.fileName(for: source) }
        return String(base.prefix(120)) + ".pdf"
    }
}
