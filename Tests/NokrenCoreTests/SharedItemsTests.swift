import Foundation
import Testing
@testable import NokrenCore

struct SharedItemsTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "nokren-shared-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The bytes ShareViewController writes for a shared web page.
    private func writeLinks(_ links: [String], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["links": links]).write(to: url)
    }

    @Test func copiesMoveOutOfTheExtensionFolderAndLinksAreRead() throws {
        let base = try folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let temporary = base.appending(path: "tmp"), downloads = base.appending(path: "Downloads")
        let image = temporary.appending(path: "A/Photo.heic"), list = temporary.appending(path: "B/links.nokrenlinks")
        try FileManager.default.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("heic".utf8).write(to: image)
        try writeLinks(["https://example.com/watch?v=1", "file:///etc/passwd", "javascript:alert(1)"], to: list)
        let original = base.appending(path: "Movies/clip.mp4")

        let adoption = SharedItems.adopt([original, image, list], temporary: temporary, destination: downloads)

        #expect(adoption.failed.isEmpty)
        #expect(adoption.inputs == [original, downloads.appending(path: "Photo.heic"), URL(string: "https://example.com/watch?v=1")!])
        #expect(try Data(contentsOf: downloads.appending(path: "Photo.heic")) == Data("heic".utf8))
        // Nothing of the share stays behind in the extension's folder.
        #expect(try FileManager.default.contentsOfDirectory(atPath: temporary.path).isEmpty)
    }

    @Test func takenNamesAreNotReplaced() throws {
        let base = try folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let temporary = base.appending(path: "tmp"), downloads = base.appending(path: "Downloads")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: downloads.appending(path: "Image.png"))
        let shared = temporary.appending(path: "C/Image.png")
        try FileManager.default.createDirectory(at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("shared".utf8).write(to: shared)

        let adoption = SharedItems.adopt([shared], temporary: temporary, destination: downloads)

        #expect(adoption.inputs == [downloads.appending(path: "Image 2.png")])
        #expect(try Data(contentsOf: downloads.appending(path: "Image.png")) == Data("mine".utf8))
    }

    @Test func linkFilesElsewhereAreReadButKept() throws {
        let base = try folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let list = base.appending(path: "Desktop/saved.nokrenlinks")
        try writeLinks(["https://example.com/a"], to: list)

        let adoption = SharedItems.adopt([list], temporary: base.appending(path: "tmp"), destination: base.appending(path: "Downloads"))

        #expect(adoption.inputs == [URL(string: "https://example.com/a")!])
        #expect(FileManager.default.fileExists(atPath: list.path))
    }

    @Test func oversizedOrMalformedLinkFilesGiveNoLinks() throws {
        let base = try folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let big = base.appending(path: "big.nokrenlinks"), broken = base.appending(path: "broken.nokrenlinks")
        try writeLinks([String](repeating: "https://example.com/\(String(repeating: "a", count: 100))", count: 12_000), to: big)
        try Data("not json".utf8).write(to: broken)

        #expect(SharedItems.links(in: big).isEmpty)
        #expect(SharedItems.links(in: broken).isEmpty)
    }

    @Test func aFolderNamedLikeTheExtensionsIsNotInside() {
        let temporary = URL(filePath: "/home/Library/Containers/app.nokren.Nokren.Share/Data/tmp", directoryHint: .isDirectory)
        let sibling = URL(filePath: "/home/Library/Containers/app.nokren.Nokren.Share/Data/tmp-other/x.png")

        #expect(SharedItems.adopt([sibling], temporary: temporary, destination: URL(filePath: "/nonexistent")).inputs == [sibling])
        #expect(SharedItems.extensionTemporaryDirectory(appIdentifier: "app.nokren.Nokren", home: URL(filePath: "/home")) == temporary)
    }
}
