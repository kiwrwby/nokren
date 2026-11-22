import Foundation

/// A tool as `tools/list` describes it.
public struct MCPTool: Sendable {
    public var name: String
    public var title: String
    public var description: String
    public var inputSchema: JSONValue
    public var annotations: JSONValue

    var definition: JSONValue {
        ["name": .string(name), "title": .string(title), "description": .string(description),
         "inputSchema": inputSchema, "annotations": annotations]
    }
}

/// What a tool call produced. `isError` results are tool execution errors the model can act on;
/// protocol problems (unknown tool) are JSON-RPC errors instead.
public struct MCPToolResult: Sendable {
    public var content: [JSONValue]
    public var structuredContent: JSONValue?
    public var isError: Bool

    /// The value as structured content plus the same JSON as text, for clients that read only `content`.
    public static func structured(_ value: JSONValue) -> MCPToolResult {
        MCPToolResult(content: [["type": "text", "text": .string(String(decoding: value.line(), as: UTF8.self))]],
                      structuredContent: value, isError: false)
    }

    public static func error(_ message: String) -> MCPToolResult {
        MCPToolResult(content: [["type": "text", "text": .string(message)]], structuredContent: nil, isError: true)
    }

    var json: JSONValue {
        var result: [String: JSONValue] = ["content": .array(content), "isError": .bool(isError)]
        if let structuredContent { result["structuredContent"] = structuredContent }
        return .object(result)
    }
}

public protocol MCPToolHandler: Sendable {
    var tools: [MCPTool] { get async }
    var instructions: String { get }
    /// nil when there is no tool by that name.
    func call(_ name: String, arguments: [String: JSONValue]) async -> MCPToolResult?
}

/// JSON-RPC over newline-delimited messages, serving two protocol eras at once:
/// - 2026-07-28 ("modern"): stateless; every request carries its version and client capabilities in `_meta`.
/// - 2025-11-25, 2025-06-18, 2025-03-26 ("legacy"): an `initialize` handshake scoped to the process.
/// Installed clients differ (Claude Code probes `server/discover` and falls back; Codex and OpenCode only
/// send `initialize`), so both are served. Requests run concurrently; each can be cancelled.
public actor MCPServer {
    public static let modernVersions = ["2026-07-28"]
    public static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26"]
    public static let serverInfo: JSONValue = ["name": "nokren", "title": "Nokren", "version": "0.1.0"]
    /// Concurrent requests one client may have open; more are refused rather than queued without bound.
    static let maxInFlight = 32

    private let handler: any MCPToolHandler
    private let send: @Sendable (Data) -> Void
    private var legacyVersion: String?
    /// Open requests by id. The token tells a request apart from a later one that reuses its id after a
    /// cancellation (the client may: a cancelled request never gets a response).
    private var inFlight: [JSONValue: (token: UUID, task: Task<Void, Never>)] = [:]

    public init(handler: any MCPToolHandler, send: @escaping @Sendable (Data) -> Void) {
        self.handler = handler
        self.send = send
    }

    public var hasRequestsInFlight: Bool { !inFlight.isEmpty }

    /// One line from the client.
    public func receive(_ line: Data) {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: line) else {
            return reply(nil, error: -32700, "Parse error: each line must be one JSON-RPC message.")
        }
        guard case .object(let fields) = message else {
            return reply(nil, error: -32600, "Invalid request: send one JSON-RPC object per line; batches aren't supported.")
        }
        let id = fields["id"]
        guard fields["jsonrpc"] == "2.0", let method = fields["method"]?.stringValue else {
            // A response from the client (this server sends no requests) is ignored; anything else is invalid.
            if fields["method"] == nil, fields["result"] != nil || fields["error"] != nil { return }
            return reply(Self.usable(id), error: -32600, "Invalid request: expected jsonrpc \"2.0\" and a method.")
        }
        let params = fields["params"]
        guard let id else { return notification(method, params) }
        guard Self.usable(id) != nil else {
            return reply(nil, error: -32600, "Invalid request: the id must be a string or an integer.")
        }
        guard inFlight[id] == nil else {
            return reply(id, error: -32600, "Invalid request: id \(String(decoding: id.line(), as: UTF8.self)) is already in use by an unfinished request.")
        }
        guard inFlight.count < Self.maxInFlight else {
            return reply(id, error: -32603, "Too many requests in progress (\(Self.maxInFlight)). Wait for some to finish.")
        }
        let token = UUID()
        inFlight[id] = (token, Task { await self.respond(to: id, token: token, method: method, params: params) })
    }

    /// A line over the transport's size limit, discarded unread.
    public func rejectOversizedMessage() {
        reply(nil, error: -32700, "Parse error: the message is larger than the 4 MB limit.")
    }

    /// Cancels every open request, for shutdown.
    public func cancelAll() {
        for request in inFlight.values { request.task.cancel() }
        inFlight.removeAll()
    }

    private func notification(_ method: String, _ params: JSONValue?) {
        switch method {
        case "notifications/cancelled":
            guard let requestID = params?["requestId"], let request = inFlight.removeValue(forKey: requestID) else { return }
            request.task.cancel()
        default:
            // notifications/initialized and anything unknown: nothing to do.
            break
        }
    }

    private func respond(to id: JSONValue, token: UUID, method: String, params: JSONValue?) async {
        let response = await answer(method: method, params: params)
        // A cancelled request was already removed and gets no response at all.
        guard inFlight[id]?.token == token else { return }
        inFlight[id] = nil
        switch response {
        case .success(let result): send(JSONValue.object(["jsonrpc": "2.0", "id": id, "result": result]).line())
        case .failure(let failure): send(Self.errorMessage(id, failure.code, failure.message, data: failure.data).line())
        }
    }

    struct Failure: Error {
        var code: Int64
        var message: String
        var data: JSONValue?
    }

    private func answer(method: String, params: JSONValue?) async -> Result<JSONValue, Failure> {
        let meta = params?["_meta"]
        let supported = (Self.modernVersions + Self.legacyVersions).map(JSONValue.string)
        if let version = meta?["io.modelcontextprotocol/protocolVersion"] {
            guard let version = version.stringValue else {
                return .failure(Failure(code: -32602, message: "io.modelcontextprotocol/protocolVersion must be a string."))
            }
            guard Self.modernVersions.contains(version) else {
                return .failure(Failure(code: -32022, message: "Unsupported protocol version",
                                        data: ["supported": .array(supported), "requested": .string(version)]))
            }
            guard meta?["io.modelcontextprotocol/clientCapabilities"]?.objectValue != nil else {
                return .failure(Failure(code: -32602, message: "Missing io.modelcontextprotocol/clientCapabilities in _meta."))
            }
            return await modern(method: method, params: params).map { result in
                var fields = result.objectValue ?? [:]
                fields["resultType"] = "complete"
                fields["_meta"] = ["io.modelcontextprotocol/serverInfo": Self.serverInfo]
                return .object(fields)
            }
        }
        if method == "initialize" { return .success(initialize(params)) }
        // Legacy clients may ping at any time, before initialize too.
        if method == "ping" { return .success([:]) }
        guard legacyVersion != nil else {
            return .failure(Failure(code: -32602, message: "Missing io.modelcontextprotocol/protocolVersion in _meta. This server speaks "
                + "\(Self.modernVersions.joined(separator: ", ")) per request, or \(Self.legacyVersions.joined(separator: ", ")) after initialize.",
                data: ["supported": .array(supported)]))
        }
        return await common(method: method, params: params)
    }

    private func modern(method: String, params: JSONValue?) async -> Result<JSONValue, Failure> {
        guard method == "server/discover" else { return await common(method: method, params: params) }
        // serverInfo goes into _meta with every modern result (see `answer`).
        return .success([
            "supportedVersions": .array((Self.modernVersions + Self.legacyVersions).map(JSONValue.string)),
            "capabilities": ["tools": [:]],
            "instructions": .string(handler.instructions),
        ])
    }

    /// Legacy handshake: the client's version if this server speaks it, otherwise the newest legacy one
    /// (the client then decides whether it can continue).
    private func initialize(_ params: JSONValue?) -> JSONValue {
        let requested = params?["protocolVersion"]?.stringValue ?? ""
        let version = Self.legacyVersions.contains(requested) ? requested : Self.legacyVersions[0]
        legacyVersion = version
        return ["protocolVersion": .string(version), "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": Self.serverInfo, "instructions": .string(handler.instructions)]
    }

    /// Methods with the same meaning in both eras.
    private func common(method: String, params: JSONValue?) async -> Result<JSONValue, Failure> {
        switch method {
        case "ping":
            return .success([:])
        case "tools/list":
            return .success(["tools": .array(await handler.tools.map(\.definition))])
        case "tools/call":
            guard let name = params?["name"]?.stringValue else {
                return .failure(Failure(code: -32602, message: "tools/call needs a tool name."))
            }
            let arguments: [String: JSONValue]
            switch params?["arguments"] {
            case nil, .null: arguments = [:]
            case .object(let object): arguments = object
            default: return .failure(Failure(code: -32602, message: "Tool arguments must be an object."))
            }
            guard let result = await handler.call(name, arguments: arguments) else {
                return .failure(Failure(code: -32602, message: "Unknown tool: \(name)"))
            }
            return .success(result.json)
        default:
            return .failure(Failure(code: -32601, message: "Method not found: \(method)"))
        }
    }

    private func reply(_ id: JSONValue?, error code: Int64, _ message: String) {
        send(Self.errorMessage(id, code, message, data: nil).line())
    }

    private static func errorMessage(_ id: JSONValue?, _ code: Int64, _ message: String, data: JSONValue?) -> JSONValue {
        var error: [String: JSONValue] = ["code": .int(code), "message": .string(message)]
        if let data { error["data"] = data }
        return ["jsonrpc": "2.0", "id": id ?? .null, "error": .object(error)]
    }

    /// JSON-RPC ids are strings or integers; MCP forbids null.
    private static func usable(_ id: JSONValue?) -> JSONValue? {
        switch id {
        case .string, .int: id
        default: nil
        }
    }
}
