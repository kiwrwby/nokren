import Foundation
import Observation

/// Codable so history and the CLI share one description of an operation.
public enum JobSpec: Codable, Sendable, Hashable {
    case download(DownloadRequest)
    case convertImage(ImageConversionRequest)
    case convertMedia(MediaConversionRequest)
    case transcribe(TranscriptionRequest)
    case convertDocument(DocumentConversionRequest)
    case fetchDocument(WebDocumentRequest)
    case convertArticle(ArticleConversionRequest)

    public var lane: JobLane {
        switch self {
        case .download, .fetchDocument: .network
        case .convertImage, .convertMedia, .transcribe, .convertDocument, .convertArticle: .local
        }
    }

    public var resource: JobResource? {
        switch self {
        case .convertMedia(let request) where request.options.purpose == .convertVideo: .videoEncode
        case .transcribe: .transcription
        default: nil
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

    /// The file a job reads; nil for links.
    public var sourceFile: URL? {
        switch self {
        case .convertImage(let request): request.source
        case .convertMedia(let request): request.source
        case .transcribe(let request): request.source
        case .convertDocument(let request): request.source
        case .convertArticle(let request): request.source
        case .download, .fetchDocument: nil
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

    public var isDocumentConversion: Bool {
        switch self {
        case .convertDocument, .fetchDocument, .convertArticle: true
        default: false
        }
    }
}

/// A slow download never blocks image conversion.
public enum JobLane: String, Sendable, CaseIterable {
    case network, local
}

/// Something only one job uses at a time. More of them at once only wait for it while holding a lane slot and
/// memory: three VideoToolbox encodes take as long together as one after another, and WhisperKit decodes one
/// file at a time.
public enum JobResource: Sendable, Hashable {
    case videoEncode, transcription
}

public struct JobProgress: Sendable, Equatable {
    /// nil means indeterminate.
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
    public var notes: [String]
    /// Transcription: the language of the speech (Whisper code), and Whisper's probability when it detected it.
    public var language: String?
    public var languageConfidence: Double?
    /// Transcription with speaker labels: how many people the labels tell apart. nil without speaker labels.
    public var speakers: Int?

    public init(outputs: [URL], inputBytes: Int64? = nil, outputBytes: Int64? = nil, notes: [String] = [],
                language: String? = nil, languageConfidence: Double? = nil, speakers: Int? = nil) {
        self.outputs = outputs
        self.inputBytes = inputBytes
        self.outputBytes = outputBytes
        self.notes = notes
        self.language = language
        self.languageConfidence = languageConfidence
        self.speakers = speakers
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
    public let origin: UUID?
    /// The steps a preset still has to run on this job's outputs. A failed or stopped job keeps them, so Retry goes on
    /// with the chain; `JobQueue.continueChain` takes them once.
    public internal(set) var followUps: [OperationPreset.Step]
    public internal(set) var title: String
    public internal(set) var state: JobState = .queued
    /// Incremented on every start; results from an older attempt are dropped.
    @ObservationIgnored var attempt = 0

    init(spec: JobSpec, origin: UUID? = nil, followUps: [OperationPreset.Step] = []) {
        self.spec = spec
        self.origin = origin
        self.followUps = followUps
        self.title = spec.initialTitle
    }

    public var lane: JobLane { spec.lane }
}
