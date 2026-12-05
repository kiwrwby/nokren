import Foundation
import Testing
@testable import NokrenCore

/// Downloaded model files are checked against the Hub's listing: Git LFS SHA-256 or Git's blob SHA-1.
struct FileDigestTests {
    @Test func matchesTheHubsTwoKindsOfHash() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "nokren-digest-\(UUID().uuidString)")
        try Data("hello\n".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        // `git hash-object` and `shasum -a 256` of the same six bytes.
        #expect(try FileDigest.matches(file, sha256: nil, blobID: "ce013625030ba8dba906f756967f9e9ca394464a", bytes: 6))
        #expect(try FileDigest.matches(file, sha256: "5891B5B522D5DF086D0FF0B110FBD9D21BB4FC7163AF34D08286A2E846F6BE03", blobID: nil, bytes: 6))
        #expect(try !FileDigest.matches(file, sha256: String(repeating: "0", count: 64), blobID: nil, bytes: 6))
        #expect(try !FileDigest.matches(file, sha256: nil, blobID: "ce013625030ba8dba906f756967f9e9ca394464b", bytes: 6))
    }
}
