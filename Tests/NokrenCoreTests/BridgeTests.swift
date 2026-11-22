import Darwin
import Foundation
import Security
import Testing
@testable import NokrenBridge

@Suite(.serialized)
final class BridgeTests {
    let folder: URL
    var socketURL: URL { folder.appending(path: "b.sock") }

    init() {
        // Short: sun_path holds 104 bytes.
        folder = URL(filePath: NSTemporaryDirectory()).appending(path: "nb-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    func request(_ op: String, _ params: [String: Any] = [:], id: String = "r1", version: Int = 1) -> Data {
        try! JSONSerialization.data(withJSONObject: ["v": version, "id": id, "op": op, "params": params])
    }

    // MARK: Requests

    @Test func validRequestsDecode() throws {
        #expect(try BridgeRequest.decode(request("app.hello")).operation == .hello)
        #expect(try BridgeRequest.decode(request("link.clean", ["links": ["https://a.example/?utm_source=x"], "copy": true])).operation
            == .cleanLinks(["https://a.example/?utm_source=x"], copy: true))
        #expect(try BridgeRequest.decode(request("media.download", ["url": "https://video.example/watch?v=1", "kind": "audio"])).operation
            == .download(URL(string: "https://video.example/watch?v=1")!, audio: true))
        let upload = UUID()
        #expect(try BridgeRequest.decode(request("document.upload.chunk", ["upload": upload.uuidString, "offset": 0, "data": Data("%PDF".utf8).base64EncodedString()])).operation
            == .uploadChunk(upload: upload, offset: 0, data: Data("%PDF".utf8)))
    }

    @Test func invalidRequestsAreRefusedWithAReason() {
        func code(_ data: Data) -> BridgeError.Code? {
            do { _ = try BridgeRequest.decode(data); return nil } catch { return error.code }
        }
        #expect(code(Data("not json".utf8)) == .badRequest)
        #expect(code(request("app.hello", version: 2)) == .unsupportedVersion)
        #expect(code(request("shell.run", ["command": "rm -rf ~"])) == .badRequest)
        #expect(code(request("app.hello", id: "")) == .badRequest)
        #expect(code(request("link.clean", ["links": []])) == .badRequest)
        #expect(code(request("link.clean", ["links": Array(repeating: "https://a.example", count: 51)])) == .badRequest)
        #expect(code(request("media.download", ["url": "https://a.example", "kind": "exe"])) == .badRequest)
        #expect(code(request("article.save", ["url": "https://a.example", "html": String(repeating: "a", count: Bridge.maxArticleHTMLBytes + 1)])) == .tooLarge)
        #expect(code(request("document.upload.begin", ["url": "https://a.example/a.pdf", "name": "a.pdf", "bytes": Bridge.maxUploadBytes + 1])) == .tooLarge)
        #expect(code(request("document.upload.chunk", ["upload": UUID().uuidString, "offset": 0,
                                                       "data": Data(count: Bridge.maxUploadChunkBytes + 1).base64EncodedString()])) == .tooLarge)
        #expect(code(request("job.reveal", ["job": "../../etc/passwd"])) == .badRequest)
        #expect(BridgeRequest.id(in: request("nope", id: "abc")) == "abc")
    }

    @Test func onlyPublicWebLinksPass() {
        for good in ["https://example.com/a?b=c", "http://8.8.8.8/", "https://[2606:4700::1111]/", "https://xn--e1afmkfd.xn--p1ai/"] {
            #expect((try? BridgeURLPolicy.webURL(good)) != nil, "\(good)")
        }
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "ftp://example.com/", "data:text/html,hi", "about:blank",
                    "http://localhost:3000/", "http://app.localhost/", "http://127.0.0.1/", "http://127.1/", "http://2130706433/",
                    "http://0x7f000001/", "http://0/", "http://[::1]/", "http://[::ffff:192.168.1.1]/", "http://[fe80::1]/",
                    "http://[fd00::1]/", "http://10.0.0.5/", "http://172.20.1.1/", "http://192.168.1.1/", "http://169.254.169.254/latest/",
                    "http://100.64.0.1/", "http://[::127.0.0.1]/", "http://[2002:c0a8:0101::1]/", "http://[2001:0:4136:e378::1]/",
                    "http://[64:ff9b:1::a00:1]/", "http://[64:ff9b::c0a8:101]/", "http://[fec0::1]/", "http://[100::1]/",
                    "http://[2001:db8::1]/", "http://[::ffff:0:a00:1]/", "http://router/", "http://printer.local/", "http://nas.lan/", "http://user:pass@example.com/",
                    "https://", "", String(repeating: "a", count: 9000)] {
            #expect((try? BridgeURLPolicy.webURL(bad)) == nil, "\(bad)")
        }
    }

    // MARK: Socket

    final class EchoHandler: BridgeHandler, @unchecked Sendable {
        let closed = DispatchSemaphore(value: 0)
        func handle(_ request: BridgeRequest, from connection: BridgeConnection) async -> Result<BridgeResult, BridgeError> {
            switch request.operation {
            case .hello:
                return .success(.hello(app: "test", version: Bridge.version))
            case .subscribe:
                connection.send(BridgeReply.event(BridgeJob(id: UUID(), kind: .download, title: "t", state: .running, fraction: 0.5)))
                return .success(.done)
            default:
                return .failure(BridgeError(.notAllowed, "no"))
            }
        }
        func connectionClosed(_ connection: BridgeConnection) { closed.signal() }
    }

    func object(_ data: Data?) -> [String: Any]? {
        data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    @Test func serverAnswersInOrderAndRefusesGarbage() throws {
        let handler = EchoHandler()
        let server = BridgeServer(socketURL: socketURL, authorize: { _ in true }, handler: handler)
        try server.start()
        defer { server.stop() }

        // The folder is private and the socket owner-only.
        var info = stat()
        #expect(lstat(folder.path, &info) == 0 && info.st_mode & 0o777 == 0o700)
        #expect(lstat(socketURL.path, &info) == 0 && info.st_mode & 0o777 == 0o600)
        #expect(throws: BridgeServer.StartError.alreadyRunning) { try BridgeServer(socketURL: socketURL, authorize: { _ in true }, handler: handler).start() }

        let client = try #require(BridgeServer.connect(to: socketURL))
        defer { close(client) }
        #expect(BridgeFrame.write(request("app.hello", id: "a"), to: client))
        #expect(BridgeFrame.write(request("job.subscribe", id: "b"), to: client))
        #expect(BridgeFrame.write(request("media.download", ["url": "http://192.168.0.1/"], id: "c"), to: client))
        let hello = try #require(object(try BridgeFrame.read(client, limit: Bridge.maxResponseBytes)))
        #expect(hello["id"] as? String == "a" && hello["ok"] as? Bool == true)
        #expect((hello["result"] as? [String: Any])?["app"] as? String == "test")
        let event = try #require(object(try BridgeFrame.read(client, limit: Bridge.maxResponseBytes)))
        #expect(event["event"] as? String == "job")
        let subscribed = try #require(object(try BridgeFrame.read(client, limit: Bridge.maxResponseBytes)))
        #expect(subscribed["id"] as? String == "b" && subscribed["ok"] as? Bool == true)
        let refused = try #require(object(try BridgeFrame.read(client, limit: Bridge.maxResponseBytes)))
        #expect(refused["id"] as? String == "c" && (refused["error"] as? [String: Any])?["code"] as? String == "unsupportedURL")

        // A length prefix past the limit ends the connection after an error.
        var huge = UInt32(Bridge.maxRequestBytes + 1)
        _ = withUnsafeBytes(of: &huge) { write(client, $0.baseAddress!, 4) }
        let tooLarge = try #require(object(try BridgeFrame.read(client, limit: Bridge.maxResponseBytes)))
        #expect((tooLarge["error"] as? [String: Any])?["code"] as? String == "tooLarge")
        #expect(try BridgeFrame.read(client, limit: Bridge.maxResponseBytes) == nil)
        #expect(handler.closed.wait(timeout: .now() + 5) == .success)
    }

    @Test func unauthorizedPeersAreDisconnectedUnanswered() throws {
        let handler = EchoHandler()
        let server = BridgeServer(socketURL: socketURL, authorize: { _ in false }, handler: handler)
        try server.start()
        defer { server.stop() }
        let client = try #require(BridgeServer.connect(to: socketURL))
        defer { close(client) }
        _ = BridgeFrame.write(request("app.hello"), to: client)
        #expect(try BridgeFrame.read(client, limit: Bridge.maxResponseBytes) == nil)
    }

    @Test func peerCodeRequirementMatchesOnlyTheExactBinary() throws {
        // This test process stands in for the host: its own on-disk code builds the requirement.
        let executable = URL(filePath: ProcessInfo.processInfo.arguments[0]).resolvingSymlinksInPath()
        let own = try #require(BridgeHostRequirement.forHost(at: executable, identifier: "unused", teamIdentifier: nil))
        let foreign = try #require(BridgeCodeRequirement("cdhash H\"\(String(repeating: "ab", count: 20))\""))

        let handler = EchoHandler()
        for (requirement, admitted) in [(own, true), (foreign, false)] {
            let server = BridgeServer(socketURL: socketURL, authorize: { $0.satisfies(requirement) }, handler: handler)
            try server.start()
            let client = try #require(BridgeServer.connect(to: socketURL))
            _ = BridgeFrame.write(request("app.hello"), to: client)
            let reply = try BridgeFrame.read(client, limit: Bridge.maxResponseBytes)
            #expect((reply != nil) == admitted)
            close(client)
            server.stop()
        }
    }

    @Test func manifestsNameTheHostAndOnlyNokrensExtensions() throws {
        let home = folder.appending(path: "home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home.appending(path: "Chromium"), withIntermediateDirectories: true)
        let locations = BridgeManifests.locations(home: home)
        #expect(locations.map(\.browser) == ["Firefox", "Chromium"])
        let host = URL(filePath: "/Applications/Nokren.app/Contents/Helpers/nokren-browser-host")
        try BridgeManifests.install(host: host, at: locations)
        let firefox = try #require(object(try Data(contentsOf: locations[0].file)))
        #expect(firefox["allowed_extensions"] as? [String] == ["browser@nokren.app"])
        #expect(firefox["path"] as? String == host.path && firefox["name"] as? String == "app.nokren.browser")
        let chromium = try #require(object(try Data(contentsOf: locations[1].file)))
        #expect(chromium["allowed_origins"] as? [String] == ["chrome-extension://jhpifcmdlajomioodlgboeipgonbcfel/"])
        #expect(BridgeManifests.installedHost(at: locations[1]) == host)
        BridgeManifests.uninstall(host: host, at: locations)
        #expect(!FileManager.default.fileExists(atPath: locations[0].file.path))
    }

    @Test func registrationRepairsItselfButLeavesAnotherWorkingCopy() throws {
        let home = folder.appending(path: "home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home.appending(path: "Google/Chrome"), withIntermediateDirectories: true)
        let locations = BridgeManifests.locations(home: home)
        // Two app copies with real executables, and one that was deleted.
        func helper(_ name: String) throws -> URL {
            let url = folder.appending(path: "\(name).app/Contents/Helpers/nokren-browser-host")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        }
        let this = try helper("This"), other = try helper("Other")
        let deleted = folder.appending(path: "Gone.app/Contents/Helpers/nokren-browser-host")

        #expect(locations.map { BridgeManifests.registration(at: $0, host: this) } == [.missing, .missing])
        try BridgeManifests.install(host: deleted, at: [locations[0]])
        try BridgeManifests.install(host: other, at: [locations[1]])
        #expect(BridgeManifests.registration(at: locations[0], host: this) == .broken)
        #expect(BridgeManifests.registration(at: locations[1], host: this) == .other(other))

        // Launch repair: the broken one is taken over, the working other copy is not.
        #expect(try BridgeManifests.repair(host: this, at: locations) == [locations[0].file])
        #expect(BridgeManifests.registration(at: locations[0], host: this) == .this)
        #expect(BridgeManifests.registration(at: locations[1], host: this) == .other(other))
        #expect(try BridgeManifests.repair(host: this, at: locations).isEmpty, "a second launch writes nothing")

        // Turning it off removes this copy's registration only.
        BridgeManifests.uninstall(host: this, at: locations)
        #expect(BridgeManifests.registration(at: locations[0], host: this) == .missing)
        #expect(BridgeManifests.registration(at: locations[1], host: this) == .other(other))
        #expect(BridgeManifests.isTranslocated(URL(filePath: "/private/var/folders/x/AppTranslocation/ABC/d/Nokren.app/Contents/Helpers/h")))
    }
}
