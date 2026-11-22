import Foundation

/// The browser bridge protocol (v1): browser extension ⇄ native host ⇄ app, the same JSON at every hop.
/// See docs/browser-extension.md. Requests are validated here, once, before anything acts on them.
public enum Bridge {
    public static let version = 1
    /// Native messaging host name, as registered in the browsers' host manifests.
    public static let hostName = "app.nokren.browser"
    /// Browser → host. Browsers allow far more; an article's HTML is the largest legitimate request.
    public static let maxRequestBytes = 16 << 20
    /// Host → browser: Chrome and Firefox drop the port on anything over 1 MB.
    public static let maxResponseBytes = 1 << 20
    public static let maxArticleHTMLBytes = 10 << 20
    public static let maxUploadBytes = 200 << 20
    public static let maxUploadChunkBytes = 512 << 10
    public static let maxLinks = 50
    public static let maxURLLength = 8192
}

public struct BridgeError: Error, Codable, Sendable, Equatable {
    public enum Code: String, Codable, Sendable {
        case badRequest, tooLarge, unsupportedVersion, unsupportedURL, appUnavailable, notAllowed, notFound, failed
    }

    public var code: Code
    public var message: String

    public init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }
}

/// What the extension may ask for. There is deliberately no operation that names a local path.
public enum BridgeOperation: Sendable, Equatable {
    case hello
    /// Cleans each link with the user's link settings; `copy` puts the result on the clipboard.
    case cleanLinks([String], copy: Bool)
    case download(URL, audio: Bool)
    case saveArticle(url: URL, title: String, html: String)
    /// Nokren fetches the PDF itself, without the browser's cookies.
    case convertDocument(URL)
    /// The browser fetched the PDF (with its own session) and streams the bytes.
    case beginUpload(name: String, bytes: Int, source: URL)
    case uploadChunk(upload: UUID, offset: Int, data: Data)
    case finishUpload(UUID)
    case listJobs
    /// Job events for this connection until it closes.
    case subscribe
    case cancelJob(UUID)
    case revealJob(UUID)
    case openJob(UUID)
}

public struct BridgeRequest: Sendable, Equatable {
    public var id: String
    public var operation: BridgeOperation

    public init(id: String, operation: BridgeOperation) {
        self.id = id
        self.operation = operation
    }

    /// The id of a request that failed validation, when it can still be read, so the error reaches
    /// the right caller.
    public static func id(in data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["id"] as? String, id.count <= 64 else { return "" }
        return id
    }

    /// Decodes and validates a request. Every rejection is a `BridgeError` with a message safe to show.
    public static func decode(_ data: Data) throws(BridgeError) -> BridgeRequest {
        guard data.count <= Bridge.maxRequestBytes else { throw BridgeError(.tooLarge, "The request is too large.") }
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: data)
        } catch {
            throw BridgeError(.badRequest, "The request isn't valid JSON for this protocol.")
        }
        guard envelope.v == Bridge.version else {
            throw BridgeError(.unsupportedVersion, "Protocol version \(envelope.v) isn't supported; this Nokren speaks \(Bridge.version).")
        }
        guard (1...64).contains(envelope.id.count) else { throw BridgeError(.badRequest, "Missing or oversized request id.") }
        let p = envelope.params ?? Params()
        let operation: BridgeOperation
        switch envelope.op {
        case "app.hello":
            operation = .hello
        case "link.clean":
            guard let links = p.links, (1...Bridge.maxLinks).contains(links.count),
                  links.allSatisfy({ !$0.isEmpty && $0.utf8.count <= Bridge.maxURLLength }) else {
                throw BridgeError(.badRequest, "link.clean takes 1–\(Bridge.maxLinks) links.")
            }
            operation = .cleanLinks(links, copy: p.copy ?? false)
        case "media.download":
            let kind = p.kind ?? "video"
            guard kind == "video" || kind == "audio" else { throw BridgeError(.badRequest, "kind must be video or audio.") }
            operation = .download(try BridgeURLPolicy.webURL(p.url), audio: kind == "audio")
        case "article.save":
            guard let html = p.html, !html.isEmpty else { throw BridgeError(.badRequest, "article.save needs the page's HTML.") }
            guard html.utf8.count <= Bridge.maxArticleHTMLBytes else { throw BridgeError(.tooLarge, "The page is larger than 10 MB.") }
            let title = String((p.title ?? "").prefix(300))
            operation = .saveArticle(url: try BridgeURLPolicy.webURL(p.url), title: title, html: html)
        case "document.convert":
            operation = .convertDocument(try BridgeURLPolicy.webURL(p.url))
        case "document.upload.begin":
            guard let bytes = p.bytes, bytes > 0 else { throw BridgeError(.badRequest, "document.upload.begin needs the size.") }
            guard bytes <= Bridge.maxUploadBytes else { throw BridgeError(.tooLarge, "PDFs over 200 MB can't be sent from the browser.") }
            let name = String((p.name ?? "").prefix(200))
            operation = .beginUpload(name: name, bytes: bytes, source: try BridgeURLPolicy.webURL(p.url))
        case "document.upload.chunk":
            guard let upload = p.upload, let offset = p.offset, offset >= 0,
                  let encoded = p.data, let data = Data(base64Encoded: encoded), !data.isEmpty else {
                throw BridgeError(.badRequest, "document.upload.chunk needs upload, offset and base64 data.")
            }
            guard data.count <= Bridge.maxUploadChunkBytes else { throw BridgeError(.tooLarge, "Chunks are at most 512 KB.") }
            operation = .uploadChunk(upload: upload, offset: offset, data: data)
        case "document.upload.finish":
            guard let upload = p.upload else { throw BridgeError(.badRequest, "document.upload.finish needs the upload id.") }
            operation = .finishUpload(upload)
        case "job.list":
            operation = .listJobs
        case "job.subscribe":
            operation = .subscribe
        case "job.cancel", "job.reveal", "job.open":
            guard let job = p.job else { throw BridgeError(.badRequest, "\(envelope.op) needs a job id.") }
            operation = envelope.op == "job.cancel" ? .cancelJob(job) : envelope.op == "job.reveal" ? .revealJob(job) : .openJob(job)
        default:
            throw BridgeError(.badRequest, "Unknown operation.")
        }
        return BridgeRequest(id: envelope.id, operation: operation)
    }

    private struct Envelope: Decodable {
        var v: Int
        var id: String
        var op: String
        var params: Params?
    }

    /// Every parameter any operation takes; each operation checks the ones it needs.
    private struct Params: Decodable {
        var links: [String]?
        var copy: Bool?
        var url: String?
        var kind: String?
        var title: String?
        var html: String?
        var name: String?
        var bytes: Int?
        var upload: UUID?
        var offset: Int?
        var data: String?
        var job: UUID?
    }
}

/// A job as the extension sees it: no paths, only what a status row needs.
public struct BridgeJob: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case download, article, document, other }
    public enum State: String, Codable, Sendable { case queued, running, succeeded, failed, cancelled }

    public var id: UUID
    public var kind: Kind
    public var title: String
    public var state: State
    public var fraction: Double?
    public var phase: String?
    /// Failure message, or a note about the result.
    public var message: String?
    /// File name of the first output, never its folder.
    public var output: String?
    public var outputs: Int

    public init(id: UUID, kind: Kind, title: String, state: State, fraction: Double? = nil, phase: String? = nil,
                message: String? = nil, output: String? = nil, outputs: Int = 0) {
        self.id = id
        self.kind = kind
        self.title = title
        self.state = state
        self.fraction = fraction
        self.phase = phase
        self.message = message
        self.output = output
        self.outputs = outputs
    }
}

public struct BridgeCleanedLink: Codable, Sendable, Equatable {
    public var input: String
    public var cleaned: String
    public var status: String

    public init(input: String, cleaned: String, status: String) {
        self.input = input
        self.cleaned = cleaned
        self.status = status
    }
}

public enum BridgeResult: Sendable, Equatable {
    case hello(app: String, version: Int)
    case cleaned([BridgeCleanedLink])
    case job(BridgeJob)
    case upload(UUID)
    case jobs([BridgeJob])
    case done
}

/// Response and event encoding. Kept as plain dictionaries of Encodable fields so the wire shape
/// is exactly what docs/browser-extension.md shows.
public enum BridgeReply {
    public static func success(_ id: String, _ result: BridgeResult) -> Data {
        encode(Success(v: Bridge.version, id: id, ok: true, result: ResultBody(result)))
    }

    public static func failure(_ id: String, _ error: BridgeError) -> Data {
        encode(Failure(v: Bridge.version, id: id, ok: false, error: error))
    }

    public static func event(_ job: BridgeJob) -> Data {
        encode(Event(v: Bridge.version, event: "job", job: job))
    }

    private static func encode(_ value: some Encodable) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)) ?? Data(#"{"v":1,"ok":false,"error":{"code":"failed","message":"Encoding failed."}}"#.utf8)
    }

    private struct Success: Encodable { var v: Int; var id: String; var ok: Bool; var result: ResultBody }
    private struct Failure: Encodable { var v: Int; var id: String; var ok: Bool; var error: BridgeError }
    private struct Event: Encodable { var v: Int; var event: String; var job: BridgeJob }

    private struct ResultBody: Encodable {
        let result: BridgeResult
        init(_ result: BridgeResult) { self.result = result }

        enum Keys: String, CodingKey { case app, version, links, job, upload, jobs }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: Keys.self)
            switch result {
            case .hello(let app, let version):
                try container.encode(app, forKey: .app)
                try container.encode(version, forKey: .version)
            case .cleaned(let links): try container.encode(links, forKey: .links)
            case .job(let job): try container.encode(job, forKey: .job)
            case .upload(let id): try container.encode(id, forKey: .upload)
            case .jobs(let jobs): try container.encode(jobs, forKey: .jobs)
            case .done: break
            }
        }
    }
}
