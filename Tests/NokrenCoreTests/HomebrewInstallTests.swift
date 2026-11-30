import Foundation
import Synchronization
import Testing
@testable import NokrenCore

/// A stand-in `brew`: the real one would change the user's Homebrew.
struct HomebrewInstallTests {
    private func fakeBrew(_ script: String) throws -> (brew: URL, folder: URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "nokren-brew-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let brew = folder.appending(path: "brew")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: brew)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: brew.path)
        return (brew, folder)
    }

    @Test func runsBrewInstallWithoutPromptsAndReportsItsSteps() async throws {
        let (brew, folder) = try fakeBrew("""
        echo "$@ $NONINTERACTIVE $HOMEBREW_NO_AUTO_UPDATE" > "$(dirname "$0")/args"
        echo "==> Fetching ffmpeg"; echo "noise"; echo "==> Pouring ffmpeg--8.0.arm64_tahoe.bottle.tar.gz"
        """)
        defer { try? FileManager.default.removeItem(at: folder) }
        let steps = Mutex<[String]>([])
        try await Toolchain.installWithHomebrew("ffmpeg", brew: brew) { step in steps.withLock { $0.append(step) } }
        #expect(try String(contentsOf: folder.appending(path: "args"), encoding: .utf8) == "install ffmpeg 1 1\n")
        #expect(steps.withLock { $0 } == ["Fetching ffmpeg", "Pouring ffmpeg--8.0.arm64_tahoe.bottle.tar.gz"])
    }

    @Test func failureCarriesBrewsLastErrorLine() async throws {
        let (brew, folder) = try fakeBrew("echo 'Error: No available formula with the name \"ffmpeg\".' >&2; echo >&2; exit 1")
        defer { try? FileManager.default.removeItem(at: folder) }
        await #expect(throws: ToolInstallError.homebrewFailed("Error: No available formula with the name \"ffmpeg\".")) {
            try await Toolchain.installWithHomebrew("ffmpeg", brew: brew)
        }
        await #expect(throws: ToolInstallError.homebrewMissing) { try await Toolchain.installWithHomebrew("ffmpeg", brew: nil) }
    }
}
