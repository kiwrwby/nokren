import Foundation
import Observation

/// Everything a job needs to run. Codable so history, CLI and future IPC share one description of an operation.
public enum JobSpec: Codable, Sendable, Hashable {
    case download(DownloadRequest)
    case convertImage(ImageConversionRequest)
    case convertMedia(MediaConversionRequest)
    case transcribe(TranscriptionRequest)
    case convertDocument(DocumentConversionRequest)
    /// A PDF link from the browser: fetched, then converted like `convertDocument`.
    case fetchDocument(WebDocumentRequest)
    /// A web page's HTML from the browser, saved as Markdown.
    case convertArticle(ArticleConversionRequest)

    public var lane: JobLane {
        switch self {
        case .download, .fetchDocument: .network
        case .convertImage, .convertMedia, .transcribe, .convertDocument, .convertArticle: .local
        }
    }

    public var initialTitle: String {
        switch self {
        case .download(let request): request.url.host() ?? request.url.absoluteString
        case .convertImage(let request): request.source.lastPathComponent
        case .convertMedia(let request): request.source.lastPathComponent
        case .transcribe(let request): request.source.lastPathComponent
        case .convertDocument(let request): request.source.lastPathComponent
        case .fetchDocument(let request): WebDocumentFetcher.fileName(for: request.url)
        case .convertArticle(let request): request.title.isEmpty ? (request.pageURL.host() ?? "Article") : request.title
        }
    }

    public var isImageConversion: Bool {
        if case .convertImage = self { true } else { false }
    }

    public var isMediaConversion: Bool {
        if case .convertMedia = self { true } else { false }
    }

    public var isTranscription: Bool {
        if case .transcribe = self { true } else { false }
    }

    /// PDF and article conversions: everything that ends as Markdown.
    public var isDocumentConversion: Bool {
        switch self {
        case .convertDocument, .fetchDocument, .convertArticle: true
        default: false
        }
    }
}

/// Jobs in different lanes don't compete for slots: a slow download never blocks image conversion.
public enum JobLane: String, Sendable, CaseIterable {
    case network, local
}

public struct JobProgress: Sendable, Equatable {
    /// nil means indeterminate (e.g. merging formats, probing a URL).
    public var fraction: Double?
    public var phase: String?
    public var title: String?
    public var bytesDone: Int64?
    public var bytesTotal: Int64?
    public var bytesPerSecond: Double?
    public var secondsRemaining: Int?
    public var itemIndex: Int?
    public var itemCount: Int?

    public init(fraction: Double? = nil, phase: String? = nil, title: String? = nil,
                bytesDone: Int64? = nil, bytesTotal: Int64? = nil, bytesPerSecond: Double? = nil,
                secondsRemaining: Int? = nil, itemIndex: Int? = nil, itemCount: Int? = nil) {
        self.fraction = fraction
        self.phase = phase
        self.title = title
        self.bytesDone = bytesDone
        self.bytesTotal = bytesTotal
        self.bytesPerSecond = bytesPerSecond
        self.secondsRemaining = secondsRemaining
        self.itemIndex = itemIndex
        self.itemCount = itemCount
    }
}

public struct JobOutcome: Sendable, Equatable, Codable {
    public var outputs: [URL]
    public var inputBytes: Int64?
    public var outputBytes: Int64?
    /// Honest caveats about the result, e.g. "only the first frame of an animated image was converted".
    public var notes: [String]

    public init(outputs: [URL], inputBytes: Int64? = nil, outputBytes: Int64? = nil, notes: [String] = []) {
        self.outputs = outputs
        self.inputBytes = inputBytes
        self.outputBytes = outputBytes
        self.notes = notes
    }
}

public struct JobFailure: Sendable, Equatable, Codable {
    public var message: String
    public var log: [String]

    public init(message: String, log: [String]) {
        self.message = message
        self.log = log
    }
}

/// Errors that carry tool output worth showing in a "details" view.
public protocol DiagnosticError: Error {
    var log: [String] { get }
}

public enum JobState: Sendable, Equatable {
    case queued
    case running(JobProgress)
    case succeeded(JobOutcome)
    case failed(JobFailure)
    case cancelled

    public var isRunning: Bool { if case .running = self { true } else { false } }
    public var isFinished: Bool {
        switch self {
        case .succeeded, .failed, .cancelled: true
        case .queued, .running: false
        }
    }
}

@MainActor
@Observable
public final class Job: Identifiable {
    public let id = UUID()
    public let spec: JobSpec
    public let createdAt = Date()
    /// The job whose result this job was started from, if any.
    public let origin: UUID?
    public internal(set) var title: String
    public internal(set) var state: JobState = .queued
    /// Incremented on every start; results from an older attempt are dropped.
    @ObservationIgnored var attempt = 0

    init(spec: JobSpec, origin: UUID? = nil) {
        self.spec = spec
        self.origin = origin
        self.title = spec.initialTitle
    }

    public var lane: JobLane { spec.lane }
}
