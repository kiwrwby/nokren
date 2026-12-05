import Foundation
import NokrenCore
@testable import NokrenMCP
import Synchronization
import Testing

/// Messages the server sent, in order, with a way to wait for the next one.
final class MCPOutbox: Sendable {
    private let lines = Mutex<[JSONValue]>([])

    func append(_ data: Data) {
        let value = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        lines.withLock { $0.append(value) }
    }

    var all: [JSONValue] { lines.withLock { $0 } }

    func response(_ id: JSONValue, timeout: Duration = .seconds(5)) async -> JSONValue? {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let found = all.first(where: { $0["id"] == id }) { return found }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }
}

/// A tool that waits until cancelled, and one that echoes.
struct MCPFakeTools: MCPToolHandler {
    var instructions: String { "test" }
    var tools: [MCPTool] {
        [MCPTool(name: "echo", title: "Echo", description: "", inputSchema: ["type": "object"], annotations: [:])]
    }

    func call(_ name: String, arguments: [String: JSONValue]) async -> MCPToolResult? {
        switch name {
        case "echo": return .structured(.object(arguments))
        case "hang":
            try? await Task.sleep(for: .seconds(30))
            return .structured("late")
        default: return nil
        }
    }
}

private let modernMeta: JSONValue = [
    "io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [:],
]

private func request(_ id: JSONValue, _ method: String, _ params: [String: JSONValue] = [:], modern: Bool = true) -> Data {
    var params = params
    if modern { params["_meta"] = modernMeta }
    return JSONValue.object(["jsonrpc": "2.0", "id": id, "method": .string(method), "params": .object(params)]).line()
}

struct MCPProtocolTests {
    let outbox = MCPOutbox()
    let server: MCPServer

    init() {
        let outbox = outbox
        server = MCPServer(handler: MCPFakeTools()) { outbox.append($0) }
    }

    @Test func modernDiscoverNamesVersionsAndServer() async throws {
        await server.receive(request("d", "server/discover"))
        let result = try #require(await outbox.response("d")?["result"])
        #expect(result["resultType"] == "complete")
        #expect(result["supportedVersions"] == ["2026-07-28", "2025-11-25", "2025-06-18", "2025-03-26"])
        #expect(result["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"] == "nokren")
        #expect(result["capabilities"]?["tools"] != nil)
    }

    @Test func unsupportedVersionListsSupportedOnes() async throws {
        let meta: JSONValue = ["io.modelcontextprotocol/protocolVersion": "1900-01-01", "io.modelcontextprotocol/clientCapabilities": [:]]
        await server.receive(JSONValue.object(["jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": ["_meta": meta]]).line())
        let error = try #require(await outbox.response(1)?["error"])
        #expect(error["code"] == .int(-32022))
        #expect(error["data"]?["requested"] == "1900-01-01")
    }

    @Test func requestsWithoutMetadataOrHandshakeAreRejected() async throws {
        await server.receive(request(1, "tools/list", modern: false))
        #expect(await outbox.response(1)?["error"]?["code"] == .int(-32602))
        // Capabilities are required with a modern version.
        await server.receive(JSONValue.object(["jsonrpc": "2.0", "id": 2, "method": "tools/list",
                                               "params": ["_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28"]]]).line())
        #expect(await outbox.response(2)?["error"]?["code"] == .int(-32602))
    }

    @Test func legacyHandshakeServesWithoutMetadata() async throws {
        await server.receive(request(0, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:]], modern: false))
        #expect(await outbox.response(0)?["result"]?["protocolVersion"] == "2025-06-18")
        await server.receive(JSONValue.object(["jsonrpc": "2.0", "method": "notifications/initialized"]).line())
        await server.receive(request(1, "tools/list", modern: false))
        let result = try #require(await outbox.response(1)?["result"])
        #expect(result["tools"] != nil)
        #expect(result["resultType"] == nil)
    }

    @Test func pingWorksBeforeTheHandshake() async throws {
        await server.receive(request(1, "ping", modern: false))
        #expect(await outbox.response(1)?["result"] == [:])
    }

    @Test func aCancelledIdCanBeReusedAtOnce() async throws {
        await server.receive(request("x", "tools/call", ["name": "hang"]))
        try await Task.sleep(for: .milliseconds(50))
        await server.receive(JSONValue.object(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": "x"]]).line())
        await server.receive(request("x", "tools/call", ["name": "echo", "arguments": ["b": 2]]))
        #expect(await outbox.response("x")?["result"]?["structuredContent"] == ["b": 2])
        try await Task.sleep(for: .milliseconds(100))
        #expect(outbox.all.filter { $0["id"] == "x" }.count == 1, "the cancelled call sends nothing, not even under the reused id")
    }

    @Test func unknownLegacyVersionGetsTheNewestLegacyOne() async throws {
        await server.receive(request(0, "initialize", ["protocolVersion": "2024-11-05"], modern: false))
        #expect(await outbox.response(0)?["result"]?["protocolVersion"] == "2025-11-25")
    }

    @Test func malformedInputGetsJSONRPCErrors() async throws {
        await server.receive(Data("not json".utf8))
        await server.receive(Data("[1,2]".utf8))
        await server.receive(request(.null, "ping"))
        try await Task.sleep(for: .milliseconds(50))
        let codes = outbox.all.compactMap { $0["error"]?["code"] }
        #expect(codes == [.int(-32700), .int(-32600), .int(-32600)])
        #expect(outbox.all.allSatisfy { $0["id"] == .null })
    }

    @Test func unknownToolAndMethodAreProtocolErrors() async throws {
        await server.receive(request(1, "tools/call", ["name": "nope"]))
        await server.receive(request(2, "resources/list"))
        #expect(await outbox.response(1)?["error"]?["code"] == .int(-32602))
        #expect(await outbox.response(2)?["error"]?["code"] == .int(-32601))
    }

    @Test func cancelledRequestGetsNoResponseAndOthersContinue() async throws {
        await server.receive(request("slow", "tools/call", ["name": "hang"]))
        await server.receive(request("slow", "ping"))
        #expect(await outbox.response("slow")?["error"]?["code"] == .int(-32600), "a second request may not reuse an open id")
        await server.receive(JSONValue.object(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": "slow"]]).line())
        await server.receive(request("next", "tools/call", ["name": "echo", "arguments": ["a": 1]]))
        #expect(await outbox.response("next")?["result"]?["structuredContent"] == ["a": 1])
        try await Task.sleep(for: .milliseconds(100))
        #expect(outbox.all.filter { $0["id"] == "slow" }.count == 1)
        #expect(await server.hasRequestsInFlight == false)
    }
}

/// A scratch tree: root/, outside/, a fake home with protected folders.
struct MCPTree {
    let base: URL
    var root: String { base.appending(path: "root").path }
    var outside: String { base.appending(path: "outside").path }
    var home: String { base.appending(path: "home").path }
    /// An empty model store with the default policy: tests never see the user's models or settings.
    func models(_ policy: ModelDownloadPolicy = .ask) -> @Sendable () -> TranscriptionModelSettings {
        var settings = TranscriptionModelSettings()
        settings.policy = policy
        settings.folder = base.appending(path: "models", directoryHint: .isDirectory)
        return { [settings] in settings }
    }

    init() throws {
        base = URL(filePath: AccessPolicy.realPath(FileManager.default.temporaryDirectory.path)!)
            .appending(path: "nokren-mcp-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fm = FileManager.default
        for folder in ["root/sub", "outside", "home/.ssh", "home/Library/Mail", "home/Library/Mobile Documents/x", "home/Documents"] {
            try fm.createDirectory(at: base.appending(path: folder), withIntermediateDirectories: true)
        }
        for file in ["root/a.txt", "root/sub/b.txt", "outside/secret.txt", "home/.ssh/id", "home/Library/Mail/m", "home/Library/Mobile Documents/x/doc.pdf", "home/Documents/d.txt"] {
            try Data("x".utf8).write(to: base.appending(path: file))
        }
        try fm.createSymbolicLink(atPath: root + "/escape", withDestinationPath: outside)
        try fm.createSymbolicLink(atPath: root + "/escape.txt", withDestinationPath: outside + "/secret.txt")
        try fm.createSymbolicLink(atPath: root + "/inner.txt", withDestinationPath: root + "/sub/b.txt")
    }

    func remove() { try? FileManager.default.removeItem(at: base) }
}

struct AccessPolicyTests {
    @Test func broadRootsAreRefused() throws {
        let tree = try MCPTree()
        defer { tree.remove() }
        #expect(throws: AccessError.self) { try AccessPolicy(roots: ["/"], home: tree.home) }
        #expect(throws: AccessError.self) { try AccessPolicy.forLaunch(roots: [], currentDirectory: tree.home, home: tree.home) }
        #expect(throws: AccessError.self) { try AccessPolicy.forLaunch(roots: [], currentDirectory: "/", home: tree.home) }
        #expect(throws: AccessError.self) { try AccessPolicy(roots: [tree.home + "/.ssh"], home: tree.home) }
        #expect(throws: AccessError.self) { try AccessPolicy(roots: [tree.home + "/Library"], home: tree.home) }
        #expect(throws: AccessError.self) { try AccessPolicy(roots: [tree.base.appending(path: "missing").path], home: tree.home) }
        #expect(try AccessPolicy.forLaunch(roots: [], currentDirectory: tree.root, home: tree.home).roots == [tree.root])
    }

    @Test func sourcesStayInsideRootsThroughLinksAndDots() throws {
        let tree = try MCPTree()
        defer { tree.remove() }
        let policy = try AccessPolicy(roots: [tree.root], home: tree.home)
        #expect(try policy.source("a.txt", maxBytes: 10).path == tree.root + "/a.txt")
        #expect(try policy.source("inner.txt", maxBytes: 10).path == tree.root + "/sub/b.txt")
        #expect(try policy.source("sub/../a.txt", maxBytes: 10).path == tree.root + "/a.txt")
        for escape in ["escape.txt", "escape/secret.txt", "../outside/secret.txt", tree.outside + "/secret.txt", "/etc/hosts"] {
            #expect(throws: AccessError.self, "\(escape)") { try policy.source(escape, maxBytes: 10) }
        }
        #expect(throws: AccessError.self) { try policy.source("sub", maxBytes: 10) }
        #expect(throws: AccessError.self) { try policy.source("missing.txt", maxBytes: 10) }
        #expect(throws: AccessError.self) { try policy.source("a.txt", maxBytes: 0) }
        #expect(throws: AccessError.self) { try policy.source("a\0.txt", maxBytes: 10) }
    }

    @Test func protectedLocationsStayClosedEvenUnderAHomeRoot() throws {
        let tree = try MCPTree()
        defer { tree.remove() }
        let policy = try AccessPolicy(roots: [tree.home], home: tree.home)
        #expect(throws: AccessError.self) { try policy.source(".ssh/id", maxBytes: 10) }
        #expect(throws: AccessError.self) { try policy.source("Library/Mail/m", maxBytes: 10) }
        #expect(throws: AccessError.self) { try policy.outputDirectory(".ssh/new", fallback: URL(filePath: tree.home)) }
        #expect(try policy.source("Library/Mobile Documents/x/doc.pdf", maxBytes: 10).lastPathComponent == "doc.pdf")
        #expect(try policy.source("~/Documents/d.txt", maxBytes: 10).lastPathComponent == "d.txt")
    }

    @Test func outputFoldersAreCreatedOnlyInsideRoots() throws {
        let tree = try MCPTree()
        defer { tree.remove() }
        let policy = try AccessPolicy(roots: [tree.root], home: tree.home)
        let fallback = URL(filePath: tree.root)
        #expect(try policy.outputDirectory(nil, fallback: fallback) == fallback)
        #expect(try policy.outputDirectory("out/deep", fallback: fallback).path == tree.root + "/out/deep")
        #expect(FileManager.default.fileExists(atPath: tree.root + "/out/deep"))
        #expect(throws: AccessError.self) { try policy.outputDirectory("escape/new", fallback: fallback) }
        #expect(!FileManager.default.fileExists(atPath: tree.outside + "/new"))
        #expect(throws: AccessError.self) { try policy.outputDirectory("new/../../outside/x", fallback: fallback) }
        #expect(throws: AccessError.self) { try policy.outputDirectory(tree.outside + "/made", fallback: fallback) }
        #expect(throws: AccessError.self) { try policy.outputDirectory("a.txt", fallback: fallback) }
        #expect(!FileManager.default.fileExists(atPath: tree.outside + "/made"))
    }
}

/// Jobs block until released, so tests control timing.
final class MCPGate: Sendable {
    private let state = Mutex<(open: Set<String>, waiting: [String: CheckedContinuation<Void, Never>], cancelled: Set<String>)>(([], [:], []))

    var runner: JobRunner {
        { [self] spec, progress in
            guard case .convertImage(let request) = spec else { throw CancellationError() }
            let name = request.source.lastPathComponent
            progress(JobProgress(fraction: 0.5, phase: "Converting"))
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let resumeNow = state.withLock { state -> Bool in
                        if state.open.contains(name) { return true }
                        state.waiting[name] = continuation
                        return false
                    }
                    if resumeNow { continuation.resume() }
                }
            } onCancel: { [self] in
                state.withLock { $0.cancelled.insert(name) }
                open(name)
            }
            try Task.checkCancellation()
            return JobOutcome(outputs: [request.destinationDirectory.appending(path: name + ".webp")])
        }
    }

    func open(_ name: String) {
        let continuation = state.withLock { state in
            state.open.insert(name)
            return state.waiting.removeValue(forKey: name)
        }
        continuation?.resume()
    }

    func wasCancelled(_ name: String) -> Bool { state.withLock { $0.cancelled.contains(name) } }
}

@MainActor
struct NokrenToolsTests {
    let tree: MCPTree
    let gate = MCPGate()
    let tools: NokrenTools

    init() throws {
        tree = try MCPTree()
        for name in ["one.png", "two.png", "three.png"] {
            try Data("x".utf8).write(to: URL(filePath: tree.root + "/" + name))
        }
        tools = NokrenTools(policy: try AccessPolicy(roots: [tree.root], home: tree.home),
                            documentCache: tree.base.appending(path: "cache", directoryHint: .isDirectory), modelSettings: tree.models(), runner: gate.runner)
    }

    func call(_ name: String, _ arguments: [String: JSONValue]) async -> MCPToolResult {
        await tools.call(name, arguments: arguments)!
    }

    func text(_ result: MCPToolResult) -> String { result.content.first?["text"]?.stringValue ?? "" }

    @Test func finishedWithinTheWaitReturnsOutputs() async throws {
        gate.open("one.png")
        let result = await call("nokren_convert_image", ["path": "one.png", "output_dir": "out"])
        #expect(!result.isError, "\(text(result))")
        #expect(result.structuredContent?["state"] == "succeeded")
        #expect(result.structuredContent?["outputs"] == [.string(tree.root + "/out/one.png.webp")])
        tree.remove()
    }

    @Test func longJobsReturnAnIdAndStatusWakesOnCompletion() async throws {
        let started = await call("nokren_convert_image", ["path": "two.png", "wait_seconds": 0])
        let id = try #require(started.structuredContent?["job_id"]?.stringValue)
        #expect(started.structuredContent?["state"] != "succeeded")
        Task { try? await Task.sleep(for: .milliseconds(200)); gate.open("two.png") }
        let clock = ContinuousClock()
        let begin = clock.now
        let finished = await call("nokren_job_status", ["job_id": .string(id), "wait_seconds": 20])
        #expect(finished.structuredContent?["state"] == "succeeded")
        #expect(clock.now - begin < .seconds(5), "the wait ends when the job does, not at the timeout")
        let listing = await call("nokren_job_status", [:])
        #expect(listing.structuredContent?["jobs"] != nil)
        tree.remove()
    }

    @Test func cancellingAJobStopsItsWork() async throws {
        let started = await call("nokren_convert_image", ["path": "three.png", "wait_seconds": 0])
        let id = try #require(started.structuredContent?["job_id"]?.stringValue)
        try await Task.sleep(for: .milliseconds(50))
        let cancelled = await call("nokren_cancel_job", ["job_id": .string(id)])
        #expect(cancelled.structuredContent?["state"] == "cancelled")
        try await Task.sleep(for: .milliseconds(100))
        #expect(gate.wasCancelled("three.png"))
        let unknown = await call("nokren_job_status", ["job_id": "00000000-0000-0000-0000-000000000000"])
        #expect(unknown.isError && text(unknown).contains("No job"))
        tree.remove()
    }

    @Test func aStartCallCancelledBeforeAnsweringCancelsItsJob() async throws {
        let request = Task { await call("nokren_convert_image", ["path": "one.png", "wait_seconds": 20]) }
        try await Task.sleep(for: .milliseconds(100))
        request.cancel()
        _ = await request.value
        try await Task.sleep(for: .milliseconds(100))
        #expect(gate.wasCancelled("one.png"))
        #expect(tools.queue.jobs.allSatisfy { $0.state == .cancelled })
        tree.remove()
    }

    @Test func activeJobsAreBounded() async throws {
        for _ in 0..<NokrenTools.maxActiveJobs {
            let result = await call("nokren_convert_image", ["path": "two.png", "wait_seconds": 0])
            #expect(!result.isError)
        }
        let refused = await call("nokren_convert_image", ["path": "two.png", "wait_seconds": 0])
        #expect(refused.isError && text(refused).contains("already queued or running"))
        await tools.shutdown()
        tree.remove()
    }

    @Test func argumentsAreValidated() async throws {
        // ffmpeg would follow these to other files; the names say media, the content doesn't.
        try Data("x".utf8).write(to: URL(filePath: tree.root + "/clip.mp4"))
        try Data("x".utf8).write(to: URL(filePath: tree.root + "/doc.pdf"))
        try Data("#EXTM3U\n#EXT-X-VERSION:3\n".utf8).write(to: URL(filePath: tree.root + "/list.m3u8"))
        try Data("ffconcat version 1.0\nfile 'escape/secret.txt'\n".utf8).write(to: URL(filePath: tree.root + "/concat.mp4"))
        try Data("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nx.m3u8\n".utf8).write(to: URL(filePath: tree.root + "/hls.m4a"))
        let cases: [(String, [String: JSONValue], String)] = [
            ("nokren_convert_image", [:], "Missing required argument path"),
            ("nokren_convert_image", ["path": "one.png", "colour": "red"], "Unknown argument colour"),
            ("nokren_convert_image", ["path": "one.png", "format": "bmp"], "format must be one of"),
            ("nokren_convert_image", ["path": "one.png", "quality": 101], "quality must be at most 100"),
            ("nokren_convert_image", ["path": 5], "path must be a string"),
            ("nokren_convert_image", ["path": "../outside/secret.txt"], "outside the folders"),
            ("nokren_convert_image", ["path": "missing.png"], "doesn't exist"),
            ("nokren_convert_media", ["path": "clip.mp4", "target": "audio", "format": "mp4"], "Audio format must be"),
            ("nokren_download_media", ["url": "http://127.0.0.1:8080/x"], "Only public http(s) links"),
            ("nokren_download_media", ["url": "file:///etc/passwd"], "Only public http(s) links"),
            ("nokren_download_media", ["url": "https://example.com/v", "output_dir": "../outside"], "outside the folders"),
            ("nokren_clean_link", ["urls": []], "Pass 1 to 100 links"),
            ("nokren_document_read", ["path": "one.png", "chunk": "c0001"], "isn't a PDF"),
            ("nokren_document_read", ["path": "doc.pdf", "pages": "40-abc"], "pages takes N or N-M"),
            ("nokren_document_read", ["path": "doc.pdf", "pages": "-5"], "pages takes N or N-M"),
            ("nokren_convert_media", ["path": "one.png", "target": "audio"], "isn't an audio or video file"),
            ("nokren_convert_media", ["path": "list.m3u8", "target": "audio"], "isn't an audio or video file"),
            ("nokren_transcribe", ["path": "concat.mp4"], "is a playlist"),
            ("nokren_convert_media", ["path": "hls.m4a", "target": "video"], "is a playlist"),
            ("nokren_download_media", ["url": "https://example.com/v", "playlist": true], "Unknown argument playlist"),
        ]
        for (tool, arguments, expected) in cases {
            let result = await call(tool, arguments)
            #expect(result.isError, "\(tool) \(arguments)")
            #expect(text(result).contains(expected), "\(tool): \(text(result))")
        }
        #expect(tools.queue.jobs.isEmpty, "nothing starts on invalid input")
        tree.remove()
    }

    @Test func downloadsAreConfinedToOneItem() async throws {
        _ = await call("nokren_download_media", ["url": "https://www.youtube.com/playlist?list=PL0", "wait_seconds": 0])
        guard case .download(let request) = tools.queue.jobs.first?.spec else { Issue.record("no download job"); return }
        #expect(request.fromBrowser, "agent links get the browser confinement")
        #expect(request.options.maxItems == 1 && !request.options.allowPlaylist)
        #expect(request.destination.path == tree.root)
        await tools.shutdown()
        tree.remove()
    }

    @Test func nothingStartsAfterShutdown() async throws {
        await tools.shutdown()
        let result = await call("nokren_convert_image", ["path": "one.png"])
        #expect(result.isError && text(result).contains("shutting down"))
        #expect(tools.queue.jobs.isEmpty)
        tree.remove()
    }

    @Test func missingModelNeedsExplicitDownloadConsent() async throws {
        try Data("x".utf8).write(to: URL(filePath: tree.root + "/talk.m4a"))
        let result = await call("nokren_transcribe", ["path": "talk.m4a", "model": "base"])
        #expect(result.isError && text(result).contains("allow_model_download"))
        #expect(tools.queue.jobs.isEmpty)
        tree.remove()
    }

    /// The user's policy decides, not the agent: offline refuses even with consent, automatic needs none.
    @Test func downloadPolicyBindsTheAgent() async throws {
        try Data("x".utf8).write(to: URL(filePath: tree.root + "/talk.m4a"))
        func server(_ policy: ModelDownloadPolicy) throws -> NokrenTools {
            NokrenTools(policy: try AccessPolicy(roots: [tree.root], home: tree.home),
                        documentCache: tree.base.appending(path: "cache", directoryHint: .isDirectory), modelSettings: tree.models(policy), runner: gate.runner)
        }
        let offline = try server(.offline)
        let refused = await offline.call("nokren_transcribe", arguments: ["path": "talk.m4a", "model": "base", "allow_model_download": true, "wait_seconds": 0])!
        #expect(refused.isError && text(refused).contains("Offline Only"), "\(text(refused))")
        #expect(offline.queue.jobs.isEmpty)
        #expect(await offline.call("nokren_capabilities", arguments: [:])!.structuredContent?["transcription_download_policy"] == "offline")

        let automatic = try server(.automatic)
        let started = await automatic.call("nokren_transcribe", arguments: ["path": "talk.m4a", "model": "base", "language": "uz", "wait_seconds": 0])!
        #expect(!started.isError, "\(text(started))")
        #expect(automatic.queue.jobs.count == 1)
        if case .transcribe(let request) = automatic.queue.jobs.first?.spec { #expect(request.options.language == "uz") }

        // English-only models take English; unknown languages are named as such.
        let english = await automatic.call("nokren_transcribe", arguments: ["path": "talk.m4a", "model": "base.en", "language": "ru", "wait_seconds": 0])!
        #expect(english.isError && text(english).contains("English-only"), "\(text(english))")
        let unknown = await automatic.call("nokren_transcribe", arguments: ["path": "talk.m4a", "language": "klingon", "wait_seconds": 0])!
        #expect(unknown.isError && text(unknown).contains("klingon"))
        await offline.shutdown()
        await automatic.shutdown()
        tree.remove()
    }

    /// The speaker model is a second download under the same policy; speaker options pass through to the job.
    @Test func speakerIdentificationFollowsTheDownloadPolicy() async throws {
        try Data("x".utf8).write(to: URL(filePath: tree.root + "/talk.m4a"))
        // An installed transcription model, so only the speaker model is missing.
        let model = tree.base.appending(path: "models/openai_whisper-base", directoryHint: .isDirectory)
        for part in ["AudioEncoder.mlmodelc", "TextDecoder.mlmodelc", "MelSpectrogram.mlmodelc"] {
            try FileManager.default.createDirectory(at: model.appending(path: part), withIntermediateDirectories: true)
            try Data([0]).write(to: model.appending(path: part).appending(path: "coremldata.bin"))
        }
        for file in ["config.json", "tokenizer.json", "tokenizer_config.json"] { try Data("{}".utf8).write(to: model.appending(path: file)) }
        func server(_ policy: ModelDownloadPolicy) throws -> NokrenTools {
            NokrenTools(policy: try AccessPolicy(roots: [tree.root], home: tree.home),
                        documentCache: tree.base.appending(path: "cache", directoryHint: .isDirectory), modelSettings: tree.models(policy), runner: gate.runner)
        }
        let speakers: [String: JSONValue] = ["path": "talk.m4a", "model": "base", "identify_speakers": true, "wait_seconds": 0]
        let offline = try server(.offline)
        let refused = await offline.call("nokren_transcribe", arguments: speakers)!
        #expect(refused.isError && text(refused).contains("speaker model") && text(refused).contains("Offline Only"), "\(text(refused))")
        let ask = try server(.ask)
        let asked = await ask.call("nokren_transcribe", arguments: speakers)!
        #expect(asked.isError && text(asked).contains("allow_model_download"), "\(text(asked))")
        #expect(offline.queue.jobs.isEmpty && ask.queue.jobs.isEmpty)
        #expect(await ask.call("nokren_capabilities", arguments: [:])!.structuredContent?["speaker_model"]?["downloaded"] == false)

        var agreed = speakers
        agreed["allow_model_download"] = true
        agreed["speaker_count"] = 3
        agreed["speaker_names"] = ["Ana", "Bo"]
        let started = await ask.call("nokren_transcribe", arguments: agreed)!
        #expect(!started.isError, "\(text(started))")
        if case .transcribe(let request) = ask.queue.jobs.first?.spec {
            #expect(request.options.identifiesSpeakers && request.options.speakerCount == 3 && request.options.speakerNames == ["Ana", "Bo"])
        }
        let stray = await ask.call("nokren_transcribe", arguments: ["path": "talk.m4a", "model": "base", "speaker_count": 2, "wait_seconds": 0])!
        #expect(stray.isError && text(stray).contains("identify_speakers"))
        let tooMany = await ask.call("nokren_transcribe", arguments: ["path": "talk.m4a", "identify_speakers": true, "speaker_count": .int(Int64(SpeakerModel.maxSpeakerCount + 1))])!
        #expect(tooMany.isError && text(tooMany).contains("at most \(SpeakerModel.maxSpeakerCount)"))
        await offline.shutdown()
        await ask.shutdown()
        tree.remove()
    }

    @Test func modelDownloadsOverTheServerLimitAreRefusedBeforeAnyJob() async throws {
        try Data("x".utf8).write(to: URL(filePath: tree.root + "/talk.m4a"))
        let arguments: [String: JSONValue] = ["path": "talk.m4a", "model": "large-v3", "allow_model_download": true, "wait_seconds": 0]
        let refused = await call("nokren_transcribe", arguments)
        #expect(refused.isError && text(refused).contains("--max-model-download-mb"), "\(text(refused))")
        #expect(tools.queue.jobs.isEmpty)
        #expect(await call("nokren_capabilities", [:]).structuredContent?["model_download_limit_mb"] == 1024)

        // The user who starts the server raises the limit; the call is accepted (the gated runner downloads nothing).
        let raised = NokrenTools(policy: try AccessPolicy(roots: [tree.root], home: tree.home),
                                 documentCache: tree.base.appending(path: "cache", directoryHint: .isDirectory),
                                 modelDownloadLimit: 4000 * 1_000_000, modelSettings: tree.models(), runner: gate.runner)
        let accepted = await raised.call("nokren_transcribe", arguments: arguments)!
        #expect(!text(accepted).contains("limit"), "\(text(accepted))")
        #expect(raised.queue.jobs.count == 1)
        await raised.shutdown()
        tree.remove()
    }

    /// A transcript of a few hours: the status carries a preview, the job list none, and nokren_read_output
    /// pages through the rest without cutting a letter.
    @Test func longTranscriptsArePreviewedAndReadInPages() async throws {
        let transcript = String(repeating: "Привет, мир — это тест 🙂 transcript line.\n", count: 3_000)
        let writer = NokrenTools(policy: try AccessPolicy(roots: [tree.root], home: tree.home),
                                 documentCache: tree.base.appending(path: "cache", directoryHint: .isDirectory),
                                 modelSettings: tree.models(),
                                 runner: { spec, _ in
                                     guard case .transcribe(let request) = spec else { throw CancellationError() }
                                     try FileManager.default.createDirectory(at: request.destinationDirectory, withIntermediateDirectories: true)
                                     let txt = request.destinationDirectory.appending(path: "talk.txt")
                                     try Data(transcript.utf8).write(to: txt)
                                     return JobOutcome(outputs: [txt, request.destinationDirectory.appending(path: "talk.srt")])
                                 })
        try Data("x".utf8).write(to: URL(filePath: tree.root + "/talk.m4a"))
        let started = await writer.call("nokren_transcribe", arguments: ["path": "talk.m4a", "allow_model_download": true, "output_dir": "out", "wait_seconds": 5])!
        let status = try #require(started.structuredContent, "\(text(started))")
        #expect(status["state"] == "succeeded", "\(text(started))")
        let preview = try #require(status["text"]?.stringValue)
        #expect(preview.count == NokrenTools.transcriptPreviewCharacters && transcript.hasPrefix(preview))
        #expect(status["text_truncated"] == true)
        #expect(status["text_bytes"] == .int(Int64(transcript.utf8.count)))
        let id = try #require(status["job_id"]?.stringValue)

        let list = await writer.call("nokren_job_status", arguments: [:])!
        #expect(!String(decoding: (list.structuredContent ?? .null).line(), as: UTF8.self).contains("Привет"), "the job list carries no transcript")

        var assembled = ""
        var offset: JSONValue = .int(0)
        var calls = 0
        while calls < 20 {
            calls += 1
            let page = await writer.call("nokren_read_output", arguments: ["job_id": .string(id), "offset": offset, "max_chars": 40_000])!
            #expect(!page.isError, "\(text(page))")
            assembled += page.content.last?["text"]?.stringValue ?? ""
            let header = try JSONDecoder().decode([String: JSONValue].self, from: Data((page.content.first?["text"]?.stringValue ?? "{}").utf8))
            guard let next = header["next_offset"] else { break }
            offset = next
        }
        #expect(assembled == transcript, "pages reassemble the file exactly (\(calls) calls)")

        let other = await writer.call("nokren_read_output", arguments: ["job_id": .string(id), "file": "../../etc/passwd"])!
        #expect(other.isError && text(other).contains("isn't a text output"))
        let missing = await writer.call("nokren_read_output", arguments: ["job_id": "00000000-0000-0000-0000-000000000000"])!
        #expect(missing.isError)
        await writer.shutdown()
        tree.remove()
    }

    /// A tools instance whose transcription jobs write `body` as talk.txt.
    func transcriber(writing body: @escaping @Sendable () -> Data) throws -> NokrenTools {
        NokrenTools(policy: try AccessPolicy(roots: [tree.root], home: tree.home),
                    documentCache: tree.base.appending(path: "cache", directoryHint: .isDirectory),
                    modelSettings: tree.models(),
                    runner: { spec, _ in
                        guard case .transcribe(let request) = spec else { throw CancellationError() }
                        try FileManager.default.createDirectory(at: request.destinationDirectory, withIntermediateDirectories: true)
                        let txt = request.destinationDirectory.appending(path: "talk.txt")
                        try body().write(to: txt)
                        return JobOutcome(outputs: [txt])
                    })
    }

    func finishedTranscription(_ tools: NokrenTools) async throws -> (id: String, status: [String: JSONValue]) {
        try Data("x".utf8).write(to: URL(filePath: tree.root + "/talk.m4a"))
        let started = await tools.call("nokren_transcribe", arguments: ["path": "talk.m4a", "allow_model_download": true, "output_dir": "out", "wait_seconds": 5])!
        let status = try #require(started.structuredContent?.objectValue, "\(text(started))")
        return (try #require(status["job_id"]?.stringValue), status)
    }

    @Test func outputsSwappedForALinkOrGrownTooLargeAreNotRead() async throws {
        let tools = try transcriber { Data("short transcript".utf8) }
        let (id, _) = try await finishedTranscription(tools)
        let txt = URL(filePath: tree.root + "/out/talk.txt")
        let secret = URL(filePath: tree.base.path + "/secret.txt")
        try Data("not for agents".utf8).write(to: secret)
        try FileManager.default.removeItem(at: txt)
        try FileManager.default.createSymbolicLink(at: txt, withDestinationURL: secret)
        let linked = await tools.call("nokren_read_output", arguments: ["job_id": .string(id)])!
        #expect(linked.isError && !text(linked).contains("not for agents"), "\(text(linked))")
        let status = await tools.call("nokren_job_status", arguments: ["job_id": .string(id)])!
        #expect(status.structuredContent?["text"] == nil, "the preview doesn't follow the link either")

        try FileManager.default.removeItem(at: txt)
        try Data(repeating: 0x61, count: NokrenTools.maxReadableOutputBytes + 1).write(to: txt)
        let large = await tools.call("nokren_read_output", arguments: ["job_id": .string(id)])!
        #expect(large.isError && text(large).contains("too large"))
        await tools.shutdown()
        tree.remove()
    }

    @Test func pagesAndPreviewsNeverSplitACharacter() async throws {
        let text = String(repeating: "a\r\n👩‍👩‍👧 é", count: 50)
        var rebuilt = ""
        var offset = 0
        while true {
            let page = NokrenTools.page(of: text, offset: offset, limit: 7)
            rebuilt += page.text
            guard let next = page.next else { break }
            offset = next
        }
        #expect(rebuilt == text)
        #expect(NokrenTools.page(of: text, offset: -5, limit: 3).offset == 0)
        #expect(NokrenTools.page(of: text, offset: 10_000, limit: 3).text.isEmpty)

        // A preview whose 16 KB head ends inside an emoji sequence: shown + read from text_next_offset == the file.
        let family = String(repeating: "👩‍👩‍👧", count: 1_000)
        let tools = try transcriber { Data(family.utf8) }
        let (id, status) = try await finishedTranscription(tools)
        let shown = try #require(status["text"]?.stringValue)
        let next = try #require(status["text_next_offset"])
        let rest = await tools.call("nokren_read_output", arguments: ["job_id": .string(id), "offset": next, "max_chars": 40_000])!
        #expect(shown + (rest.content.last?["text"]?.stringValue ?? "") == family)
        await tools.shutdown()
        tree.remove()
    }

    @Test func failedJobLogsAreBounded() async throws {
        let noisy = NokrenTools(policy: try AccessPolicy(roots: [tree.root], home: tree.home),
                                documentCache: tree.base.appending(path: "cache", directoryHint: .isDirectory),
                                modelSettings: tree.models(),
                                runner: { _, _ in
                                    throw TranscriptionError.engineFailed(String(repeating: "n", count: 10_000),
                                                                          log: Array(repeating: String(repeating: "l", count: 5_000), count: 100))
                                })
        let result = await noisy.call("nokren_convert_image", arguments: ["path": "one.png", "wait_seconds": 5])!
        let line = String(decoding: (result.structuredContent ?? .null).line(), as: UTF8.self)
        #expect(result.structuredContent?["state"] == "failed", "\(line.prefix(300))")
        #expect(line.utf8.count < 20 * NokrenTools.maxLogLineCharacters + NokrenTools.maxErrorCharacters + 2_000)
        await noisy.shutdown()
        tree.remove()
    }

    @Test func documentSectionsAndReadsCiteRealPages() async throws {
        let pdf = URL(filePath: tree.root + "/manual.pdf")
        let text = NSMutableAttributedString()
        text.append(DocumentFixtures.heading("Installation"))
        text.append(DocumentFixtures.paragraph(DocumentFixtures.lorem(400, seed: 1)))
        text.append(DocumentFixtures.heading("Usage"))
        text.append(DocumentFixtures.paragraph(DocumentFixtures.lorem(200, seed: 2)))
        text.append(DocumentFixtures.heading("Termination"))
        text.append(DocumentFixtures.paragraph("This licence ends automatically if you break its terms."))
        DocumentFixtures.textPDF(text, to: pdf)

        let sections = await call("nokren_document_sections", ["path": "manual.pdf", "wait_seconds": 30])
        #expect(sections.structuredContent?["status"] == "ready", "\(self.text(sections))")
        guard case .array(let listed) = sections.structuredContent?["sections"] else { Issue.record("no sections"); return }
        let termination = try #require(listed.first { $0["title"] == "Termination" }?["id"]?.stringValue)
        let read = await call("nokren_document_read", ["path": "manual.pdf", "section": .string(termination)])
        #expect(!read.isError)
        let markdown = read.content.last?["text"]?.stringValue ?? ""
        #expect(markdown.hasPrefix("<!-- page "))
        #expect(markdown.contains("ends automatically"))
        let missing = await call("nokren_document_read", ["path": "manual.pdf", "section": "s9999"])
        #expect(missing.isError && self.text(missing).contains("nokren_document_sections"))
        tree.remove()
    }
}
