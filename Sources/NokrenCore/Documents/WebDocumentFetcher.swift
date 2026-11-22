import Foundation
import NokrenBridge

/// A PDF link sent from the browser: Nokren fetches it (without the browser's cookies) and converts it
/// like a local file.
public struct WebDocumentRequest: Codable, Sendable, Hashable {
    public var url: URL
    public var destinationDirectory: URL
    public var options: DocumentOptions

    public init(url: URL, destinationDirectory: URL, options: DocumentOptions) {
        self.url = url
        self.destinationDirectory = destinationDirectory
        self.options = options
    }
}

public enum WebDocumentError: LocalizedError, Equatable {
    case refused(String)
    case http(Int)
    case tooLarge
    case notPDF
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .refused(let reason): reason
        case .http(let status): "The server answered \(status). If the PDF needs your sign-in, send it from the PDF's own tab instead."
        case .tooLarge: "The PDF is larger than 200 MB."
        case .notPDF: "The link didn't return a PDF. If it needs your sign-in, open the PDF and send it from its tab."
        case .network(let message): message
        }
    }
}

/// Fetches a public PDF into a private staging folder, then hands it to `DocumentConverter`.
/// Ephemeral session: no cookies, no cache, no credentials. Every redirect target passes the same
/// URL policy as the original link, including a DNS check.
public struct WebDocumentFetcher: Sendable {
    public static let stagingRoot = URL.cachesDirectory.appending(path: "Nokren/browser", directoryHint: .isDirectory)

    public init() {}

    public func run(_ request: WebDocumentRequest, progress: @escaping @Sendable (JobProgress) -> Void) async throws -> JobOutcome {
        let staging = Self.stagingRoot.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: staging) }
        let file = staging.appending(path: Self.fileName(for: request.url))
        try await fetch(request.url, to: file, progress: progress)
        try Task.checkCancellation()
        let conversion = DocumentConversionRequest(source: file, destinationDirectory: request.destinationDirectory, options: request.options)
        return try await DocumentConverter().run(conversion) { converting in
            // Fetching is the first tenth; conversion reports 0…1 over the rest.
            var scaled = converting
            scaled.fraction = converting.fraction.map { 0.1 + 0.9 * $0 }
            progress(scaled)
        }
    }

    func fetch(_ url: URL, to file: URL, guard egressGuard: EgressGuard = .shared,
               progress: @escaping @Sendable (JobProgress) -> Void) async throws {
        do {
            _ = try BridgeURLPolicy.webURL(url.absoluteString)
            try await BridgeURLPolicy.checkResolvedHost(of: url)
        } catch {
            throw WebDocumentError.refused(error.message)
        }
        progress(JobProgress(fraction: 0, phase: "Fetching PDF"))
        // Through EgressGuard: it resolves and checks every connection itself, so neither a redirect
        // nor a changed DNS answer can reach this Mac or the local network.
        let lease = try await egressGuard.lease()
        defer { egressGuard.release(lease) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: 1, kCFNetworkProxiesHTTPProxy as String: "127.0.0.1", kCFNetworkProxiesHTTPPort as String: Int(lease.port),
            kCFNetworkProxiesHTTPSEnable as String: 1, kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1", kCFNetworkProxiesHTTPSPort as String: Int(lease.port),
        ]
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: configuration, delegate: RedirectPolicy(proxyToken: lease.token), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let bytes: URLSession.AsyncBytes, response: URLResponse
        do {
            (bytes, response) = try await session.bytes(from: url)
        } catch let error as WebDocumentError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if egressGuard.refusedDestination(for: lease) {
                throw WebDocumentError.refused("The PDF link leads to this Mac or the local network.")
            }
            throw WebDocumentError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw WebDocumentError.notPDF }
        // A redirect the policy refused comes back as the 3xx response itself.
        if (300..<400).contains(http.statusCode) { throw WebDocumentError.refused("The link redirects to this Mac, the local network or a non-web address.") }
        if http.value(forHTTPHeaderField: EgressGuard.refusalHeader) != nil {
            throw WebDocumentError.refused("The PDF link leads to this Mac or the local network.")
        }
        guard http.statusCode == 200 else { throw WebDocumentError.http(http.statusCode) }
        let expected = http.expectedContentLength
        if expected > Int64(Bridge.maxUploadBytes) { throw WebDocumentError.tooLarge }

        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = try? FileHandle(forWritingTo: file) else { throw WebDocumentError.network("Couldn't stage the PDF.") }
        defer { try? handle.close() }
        var buffer = Data()
        buffer.reserveCapacity(1 << 16)
        var total = 0
        var checkedHeader = false
        for try await byte in bytes {
            buffer.append(byte)
            guard buffer.count >= 1 << 16 else { continue }
            total += buffer.count
            if total > Bridge.maxUploadBytes { throw WebDocumentError.tooLarge }
            if !checkedHeader {
                guard Self.looksLikePDF(buffer) else { throw WebDocumentError.notPDF }
                checkedHeader = true
            }
            try handle.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
            progress(JobProgress(fraction: expected > 0 ? 0.1 * Double(total) / Double(expected) : nil, phase: "Fetching PDF",
                                 bytesDone: Int64(total), bytesTotal: expected > 0 ? expected : nil))
        }
        total += buffer.count
        if total > Bridge.maxUploadBytes { throw WebDocumentError.tooLarge }
        if !checkedHeader, !Self.looksLikePDF(buffer) { throw WebDocumentError.notPDF }
        try handle.write(contentsOf: buffer)
    }

    /// The PDF header must appear in the first kilobyte (the spec's allowance for leading junk).
    public static func looksLikePDF(_ data: Data) -> Bool {
        data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil
    }

    /// The URL's last path component as a safe `.pdf` name.
    public static func fileName(for url: URL) -> String {
        var name = url.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? ""
        name = name.replacing(/[\/:\\\u{0}-\u{1F}]/, with: " ").trimmingCharacters(in: .whitespaces)
        while let first = name.first, first == "." || first.isWhitespace { name.removeFirst() }
        if name.isEmpty || name == "/" { name = url.host() ?? "document" }
        return String(name.prefix(120)) + ".pdf"
    }

    /// Removes staging folders older than a day (a fetch or upload whose app was killed).
    public static func removeStaleStaging() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: stagingRoot, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for folder in folders {
            let modified = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < Date(timeIntervalSinceNow: -86_400) { try? FileManager.default.removeItem(at: folder) }
        }
    }
}

/// Redirects are followed only to URLs the browser could have sent directly; the guard's 407 is
/// answered with this job's token.
private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
    let proxyToken: String

    init(proxyToken: String) {
        self.proxyToken = proxyToken
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.isProxy(), challenge.previousFailureCount == 0 else { return (.performDefaultHandling, nil) }
        return (.useCredential, URLCredential(user: EgressGuard.user, password: proxyToken, persistence: .forSession))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, (try? BridgeURLPolicy.webURL(url.absoluteString)) != nil,
              (try? await BridgeURLPolicy.checkResolvedHost(of: url)) != nil else { return nil }
        return request
    }
}
