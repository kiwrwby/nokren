import CryptoKit
import Foundation

/// Hashes a file in chunks, the way the Hugging Face Hub lists it: SHA-256 of the content for Git LFS files, Git's
/// blob SHA-1 (`"blob <size>\0"` + content) for the rest.
enum FileDigest {
    /// True when every hash the listing gave matches; a listing without hashes has nothing to check against.
    static func matches(_ file: URL, sha256: String?, blobID: String?, bytes: Int64) throws -> Bool {
        if let sha256 { return try hex(of: file, into: SHA256()) == sha256.lowercased() }
        if let blobID {
            var sha1 = Insecure.SHA1()
            sha1.update(data: Data("blob \(bytes)\0".utf8))
            return try hex(of: file, into: sha1) == blobID.lowercased()
        }
        return true
    }

    static func hex<H: HashFunction>(of file: URL, into hash: H) throws -> String {
        var hash = hash
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
