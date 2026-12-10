import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import NokrenCore

/// The Share extension's side (`SharedStaging`, compiled into it) and the app's (`SharedItems`), in temporary folders.
struct SharedItemsTests {
    private final class Fixture {
        let base: URL
        let temporary: URL
        let downloads: URL

        init() throws {
            base = FileManager.default.temporaryDirectory.appending(path: "nokren-shared-\(UUID().uuidString)", directoryHint: .isDirectory)
            temporary = base.appending(path: "tmp", directoryHint: .isDirectory)
            downloads = base.appending(path: "Downloads", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: base) }

        func adopt(_ urls: URL...) -> SharedItems.Adoption { SharedItems.adopt(urls, temporary: temporary, destination: downloads) }

        func file(_ path: String, _ contents: String) throws -> URL {
            let url = base.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url)
            return url
        }

        var staged: [String] { (try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? [] }
        var saved: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: downloads.path)) ?? []).sorted() }
    }

    // MARK: Hand-over

    @Test func copiesMoveOutOfTheExtensionFolderAndLinksAreRead() throws {
        let fixture = try Fixture()
        let staging = SharedStaging(root: fixture.temporary)
        let original = fixture.base.appending(path: "Movies/clip.mp4")
        let image = try staging.write(Data("heic".utf8), named: "Photo.heic")
        let links = try staging.writeLinks(["https://example.com/watch?v=1", "file:///etc/passwd", "javascript:alert(1)"], named: "Shared Links")

        let adoption = SharedItems.adopt([original, image] + links, temporary: fixture.temporary, destination: fixture.downloads)

        #expect(adoption.failures.isEmpty)
        #expect(adoption.inputs == [original, fixture.downloads.appending(path: "Photo.heic"), URL(string: "https://example.com/watch?v=1")!])
        #expect(try String(contentsOf: fixture.downloads.appending(path: "Photo.heic"), encoding: .utf8) == "heic")
        // Nothing of the share stays behind in the extension's folder.
        #expect(fixture.staged.isEmpty)
    }

    @Test func sameNamesInOneShareAndInTheDownloadFolderAreKeptApart() throws {
        let fixture = try Fixture()
        _ = try fixture.file("Downloads/Image.png", "mine")
        let staging = SharedStaging(root: fixture.temporary)
        let items = try ["first", "second"].map { try staging.write(Data($0.utf8), named: "Image.png") }

        #expect(fixture.adopt(items[0], items[1]).inputs == ["Image 2.png", "Image 3.png"].map { fixture.downloads.appending(path: $0) })
        #expect(try String(contentsOf: fixture.downloads.appending(path: "Image.png"), encoding: .utf8) == "mine")
    }

    @Test func sharesArrivingAtOnceAllLand() async throws {
        let fixture = try Fixture()
        let (temporary, downloads) = (fixture.temporary, fixture.downloads)
        let names = try await withThrowingTaskGroup(of: [URL].self) { group in
            for number in 0..<20 {
                group.addTask {
                    let staging = SharedStaging(root: temporary)
                    let item = try staging.write(Data("\(number)".utf8), named: "Image.png")
                    SharedStaging.removeStale(in: temporary)
                    return SharedItems.adopt([item], temporary: temporary, destination: downloads).inputs
                }
            }
            return try await group.reduce(into: Set<URL>()) { $0.formUnion($1) }
        }
        #expect(names.count == 20)
        #expect(try Set(names.map { try String(contentsOf: $0, encoding: .utf8) }) == Set((0..<20).map(String.init)))
        #expect(fixture.staged.isEmpty)
    }

    @Test func aCopyThatCannotBeMovedStaysAndIsReported() throws {
        let fixture = try Fixture()
        // The download folder's path is taken by a file.
        _ = try fixture.file("Downloads", "")
        let item = try SharedStaging(root: fixture.temporary).write(Data("heic".utf8), named: "Photo.heic")

        let adoption = fixture.adopt(item)

        #expect(adoption.inputs.isEmpty)
        #expect(adoption.failures.map(\.name) == ["Photo.heic"])
        #expect(FileManager.default.fileExists(atPath: item.path))
    }

    @Test func aCancelledHandOverLeavesTheCopy() async throws {
        let fixture = try Fixture()
        let (temporary, downloads) = (fixture.temporary, fixture.downloads)
        let item = try SharedStaging(root: temporary).write(Data("heic".utf8), named: "Photo.heic")
        let adoption = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return SharedItems.adopt([item], temporary: temporary, destination: downloads)
        }.value

        #expect(adoption == SharedItems.Adoption())
        #expect(FileManager.default.fileExists(atPath: item.path))
    }

    /// The extension is sandboxed; what it stages must not make the unsandboxed app move other files of the person.
    @Test func linksOutOfTheExtensionFolderAreNotFollowed() throws {
        let fixture = try Fixture()
        let secret = try fixture.file("Documents/taxes.pdf", "private")
        let item = fixture.temporary.appending(path: "\(UUID().uuidString)/taxes.pdf")
        try FileManager.default.createDirectory(at: item.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: item, withDestinationURL: secret)
        let folder = fixture.temporary.appending(path: UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: secret.deletingLastPathComponent())

        let adoption = fixture.adopt(item, folder.appending(path: "taxes.pdf"))

        #expect(adoption.inputs.isEmpty)
        #expect(adoption.failures.count == 2)
        #expect(fixture.saved.isEmpty)
        #expect(try String(contentsOf: secret, encoding: .utf8) == "private")
    }

    @Test func otherPathsInTheExtensionFolderAreRefused() throws {
        let fixture = try Fixture()
        let paths = ["loose.png", "folder/image.png", "\(UUID().uuidString)/deeper/image.png"]
        for path in paths {
            let url = try fixture.file("tmp/\(path)", "x")
            #expect(fixture.adopt(url).failures.count == 1, "\(path)")
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test func aFolderNamedLikeTheExtensionsIsNotInside() {
        let temporary = URL(filePath: "/home/Library/Containers/app.nokren.Nokren.Share/Data/tmp", directoryHint: .isDirectory)
        let sibling = URL(filePath: "/home/Library/Containers/app.nokren.Nokren.Share/Data/tmp-other/x.png")

        #expect(!SharedItems.needsAdoption([sibling], temporary: temporary))
        #expect(SharedItems.needsAdoption([temporary.appending(path: "x.png")], temporary: temporary))
        #expect(SharedItems.adopt([sibling], temporary: temporary, destination: URL(filePath: "/nonexistent")).inputs == [sibling])
        #expect(SharedItems.extensionTemporaryDirectory(appIdentifier: "app.nokren.Nokren", home: URL(filePath: "/home")) == temporary)
    }

    // MARK: Link files

    @Test func linkFilesElsewhereAreReadButKept() throws {
        let fixture = try Fixture()
        let list = try fixture.file("Desktop/saved.nokrenlinks", #"{"links": ["https://example.com/a"]}"#)

        #expect(fixture.adopt(list).inputs == [URL(string: "https://example.com/a")!])
        #expect(FileManager.default.fileExists(atPath: list.path))
    }

    @Test(arguments: [
        "", "not json", "[]", "{}", #"{"links": []}"#, #"{"links": "https://example.com"}"#, #"{"links": [1]}"#,
        #"{"links": ["https://example.com/a", "file:///etc/passwd"]}"#,
        #"{"links": ["javascript:alert(1)"]}"#,
        #"{"links": ["nokren://example.com"]}"#,
        #"{"links": ["https://example.com/a https://example.com/b"]}"#,
        #"{"links": ["https://example.com/a\nhttps://example.com/b"]}"#,
        #"{"links": ["https://"]}"#,
        #"{"links": ["-o/tmp/x"]}"#,
    ])
    func linkFilesThatAreNotTheExtensionsGiveNothing(_ contents: String) throws {
        let fixture = try Fixture()
        let adoption = fixture.adopt(try fixture.file("broken.nokrenlinks", contents))
        #expect(adoption.inputs.isEmpty)
        #expect(adoption.failures.map(\.name) == ["broken.nokrenlinks"])
    }

    @Test func linkFilesOverTheLimitsGiveNothing() throws {
        let fixture = try Fixture()
        func refused(_ links: [String]) throws -> Bool {
            let json = try JSONEncoder().encode(["links": links])
            return try fixture.adopt(fixture.file("big.nokrenlinks", String(decoding: json, as: UTF8.self))).failures.count == 1
        }
        let many = (0...SharedStaging.maxLinks).map { "https://example.com/\($0)" }
        #expect(try refused(many))
        #expect(try !refused(Array(many.dropLast())))
        #expect(try refused(["https://example.com/" + String(repeating: "a", count: SharedStaging.maxLinkLength)]))
        #expect(try fixture.adopt(fixture.file("padded.nokrenlinks", #"{"links": ["https://example.com/a"]}"# + String(repeating: " ", count: SharedStaging.maxLinksFileSize))).failures.count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func linkFilesMustBeFiles() throws {
        let fixture = try Fixture()
        let pipe = fixture.base.appending(path: "pipe.nokrenlinks"), folder = fixture.base.appending(path: "folder.nokrenlinks")
        #expect(mkfifo(pipe.path, 0o600) == 0)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(fixture.adopt(pipe, folder).failures.count == 2)
    }

    @Test func longLinkListsAreSplitAndArriveWhole() throws {
        let fixture = try Fixture()
        let links = (0..<250).map { "https://example.com/" + String(repeating: "/", count: 7000) + "\($0)" }
        let files = try SharedStaging(root: fixture.temporary).writeLinks(links, named: "Shared Links")

        #expect(files.count == 3)
        #expect(SharedItems.adopt(files, temporary: fixture.temporary, destination: fixture.downloads).inputs.map(\.absoluteString) == links)
    }

    // MARK: Staging

    @Test func aSharedSymbolicLinkIsCopiedAsItsFile() throws {
        let fixture = try Fixture()
        let file = try fixture.file("source/real.png", "png")
        let link = fixture.base.appending(path: "link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)

        let item = try SharedStaging(root: fixture.temporary).copy(link, named: "link.png")

        #expect(fixture.adopt(item).inputs == [fixture.downloads.appending(path: "link.png")])
        #expect(try String(contentsOf: fixture.downloads.appending(path: "link.png"), encoding: .utf8) == "png")
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aFileThatCannotBeReadFailsTheCopy() throws {
        let fixture = try Fixture()
        let locked = try fixture.file("Album/a.png", "a")
        _ = try fixture.file("Album/b.png", "b")
        #expect(chmod(locked.path, 0) == 0)
        let staging = SharedStaging(root: fixture.temporary)
        #expect(throws: CocoaError.self) { try staging.copy(locked, named: "a.png") }
        #expect(throws: CocoaError.self) { try staging.copy(locked.deletingLastPathComponent(), named: "Album") }
        #expect(fixture.staged.isEmpty)
    }

    @Test func failedAndCancelledItemsLeaveNothing() throws {
        let fixture = try Fixture()
        let staging = SharedStaging(root: fixture.temporary)
        #expect(throws: (any Error).self) { try staging.copy(fixture.base.appending(path: "missing.png"), named: "missing.png") }
        #expect(throws: (any Error).self) { try staging.write(Data(), named: "a/b.png") }
        #expect(fixture.staged.isEmpty)

        _ = try staging.write(Data("x".utf8), named: "x.png")
        staging.cancel()
        #expect(fixture.staged.isEmpty)
        #expect(throws: CancellationError.self) { try staging.write(Data("y".utf8), named: "y.png") }
        #expect(fixture.staged.isEmpty)
    }

    @Test func onlyOldFoldersNobodyHoldsAreSwept() throws {
        let fixture = try Fixture()
        let active = SharedStaging(root: fixture.temporary)
        let held = try active.write(Data("held".utf8), named: "held.png")
        func abandon(_ name: String) throws -> URL { try SharedStaging(root: fixture.temporary).write(Data(), named: name).deletingLastPathComponent() }
        let left = try abandon("left.png")
        let foreign = try fixture.file("tmp/com.apple.something/state", "x").deletingLastPathComponent()
        let outside = try fixture.file("Documents/keep.txt", "x").deletingLastPathComponent()
        let link = fixture.temporary.appending(path: UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

        SharedStaging.removeStale(in: fixture.temporary)
        #expect(exists(left))

        SharedStaging.removeStale(in: fixture.temporary, now: .now + 25 * 60 * 60)
        #expect(!exists(left))
        #expect(exists(held) && exists(foreign) && exists(outside.appending(path: "keep.txt")))
        withExtendedLifetime(active) {}
    }

    // MARK: Names

    @Test(arguments: [
        ("Photo.heic", "Photo.png"), ("Version 1.2", "Version 1.2.png"), ("../../Library/x", "-..-Library-x.png"), (".hidden", "hidden.png"),
        ("a/b:c", "a-b-c.png"), ("two\nlines\u{0}", "two lines.png"), ("", "Shared Item.png"), ("  ", "Shared Item.png"), ("..", "Shared Item.png"),
        ("Фото 👩‍👩‍👧", "Фото 👩‍👩‍👧.png"),
    ])
    func suggestedNamesBecomeOneVisibleFile(_ suggested: String, _ expected: String) {
        #expect(SharedStaging.fileName(suggested, type: .png, fallback: "Shared Item") == expected)
    }

    @Test func longNamesFitWithANumberAdded() throws {
        let fixture = try Fixture()
        let name = SharedStaging.fileName(String(repeating: "Ж👩‍👩‍👧", count: 300), type: .png, fallback: "Shared Item")
        let staging = SharedStaging(root: fixture.temporary)
        let items = try (0..<2).map { _ in try staging.write(Data(), named: name) }
        #expect(fixture.adopt(items[0], items[1]).inputs.count == 2)
    }

    // MARK: Archived images

    private func archive(_ object: NSObject & NSSecureCoding) throws -> Data {
        try NSKeyedArchiver.archivedData(withRootObject: object, requiringSecureCoding: true)
    }

    private func bitmap(_ width: Int, _ height: Int) throws -> NSBitmapImageRep {
        try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    }

    @Test func anArchivedImageKeepsItsLargestPixelsAndTransparency() throws {
        let fixture = try Fixture()
        let image = NSImage(size: NSSize(width: 20, height: 10))
        image.addRepresentation(try bitmap(20, 10))
        image.addRepresentation(try bitmap(60, 30))

        let file = try #require(try SharedStaging(root: fixture.temporary).writePNG(fromArchive: archive(image), named: "Image.png"))

        let saved = try #require(NSBitmapImageRep(data: Data(contentsOf: file)))
        #expect((saved.pixelsWide, saved.pixelsHigh) == (60, 30))
        #expect(saved.hasAlpha)
    }

    @Test func archivesThatAreNoImageGiveNothing() throws {
        #expect(SharedStaging.image(fromArchive: Data("garbage".utf8)) == nil)
        #expect(SharedStaging.image(fromArchive: Data()) == nil)
        #expect(SharedStaging.image(fromArchive: try archive(NSString("text"))) == nil)
        #expect(SharedStaging.image(fromArchive: try archive(NSImage(size: NSSize(width: 10, height: 10)))) == nil)
    }

    /// 13000 × 13000 empty grey pixels are about a megabyte in the archive and 676 MB as RGBA.
    @Test func anArchivedImageThatGrowsTooLargeIsNotDecoded() throws {
        let side = 13_000
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let tiff = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(tiff, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        let data = try archive(try #require(NSImage(data: tiff as Data)))
        #expect(data.count < 4 << 20)

        #expect(SharedStaging.image(fromArchive: data) == nil)
    }
}
