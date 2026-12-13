import Foundation
import Testing
@testable import NokrenCore

/// Model download planning and the transcription availability gate. No network, no model.
struct ModelStoreTests {
    let plan = TranscriptionModel.DownloadPlan(files: [
        .init(repo: "argmaxinc/whisperkit-coreml", path: "openai_whisper-small/config.json", bytes: 2_000),
        .init(repo: "argmaxinc/whisperkit-coreml", path: "openai_whisper-small/AudioEncoder.mlmodelc/weights/weight.bin", bytes: 400_000_000),
        .init(repo: "openai/whisper-small", path: "tokenizer.json", bytes: 2_500_000),
    ])

    @Test func planOverTheLimitOrWithoutRoomIsRefused() throws {
        #expect(plan.totalBytes == 402_502_000)
        #expect(throws: Never.self) { try TranscriptionModel.check(plan, name: "openai_whisper-small", maxBytes: nil, availableBytes: nil) }
        #expect(throws: Never.self) {
            try TranscriptionModel.check(plan, name: "openai_whisper-small", maxBytes: 500_000_000, availableBytes: 10_000_000_000)
        }
        do {
            try TranscriptionModel.check(plan, name: "openai_whisper-small", maxBytes: 400_000_000, availableBytes: nil)
            Issue.record("limit not enforced")
        } catch let error as TranscriptionError {
            guard case .modelTooLarge("Small", 402_502_000, 400_000_000) = error else { Issue.record("\(error)"); return }
        }
        // Enough for the files but not the headroom: still refused, so a download never fills the volume.
        do {
            try TranscriptionModel.check(plan, name: "openai_whisper-small", maxBytes: nil, availableBytes: plan.totalBytes + 1_000)
            Issue.record("disk space not checked")
        } catch let error as TranscriptionError {
            guard case .notEnoughSpace("Small", _, _) = error else { Issue.record("\(error)"); return }
            #expect(error.localizedDescription.contains("free"))
        }
    }

    @Test func hubGlobsMatchOnlyTheNamedFile() {
        #expect(TranscriptionModel.globEscaped("openai_whisper-base/config.json") == "openai_whisper-base/config.json")
        let escaped = TranscriptionModel.globEscaped("a[1]/b*?.bin")
        #expect(escaped == #"a\[1]/b\*\?.bin"#)
        #expect(fnmatch(escaped, "a[1]/b*?.bin", 0) == 0)
        #expect(fnmatch(escaped, "a1/bxy.bin", 0) != 0)
    }

    struct UnavailableEngine: TranscriptionEngine {
        func checkAvailability() throws { throw TranscriptionError.computeUnavailable }
        func transcribe(audioFile: URL, options: TranscriptionOptions,
                        progress: @escaping @Sendable (JobProgress) -> Void) async throws -> SpeechTranscript {
            Issue.record("transcribe must not be reached")
            return SpeechTranscript(segments: [], language: nil)
        }
    }

    @Test func unavailableEngineFailsBeforeTheSourceIsTouched() async throws {
        let transcriber = Transcriber(toolchain: Toolchain.discover(), engine: UnavailableEngine())
        // A source that doesn't exist: had the probe or extraction run first, the error would be "unreadable".
        let request = TranscriptionRequest(source: URL(filePath: "/nonexistent/talk.mp4"), destinationDirectory: FileManager.default.temporaryDirectory,
                                           options: TranscriptionOptions())
        await #expect(throws: TranscriptionError.self) { try await transcriber.run(request) { _ in } }
        do {
            _ = try await transcriber.run(request) { _ in }
        } catch {
            #expect(error.localizedDescription.contains("IOSurface"))
        }
    }

    @Test func ioSurfaceIsAvailableOutsideASandbox() {
        #expect(SandboxProbe.canCreateIOSurface)
    }

    /// Run with `swift test --arch x86_64` under Rosetta for the Intel side.
    @Test func intelIsRefusedBeforeWhisperKitRuns() {
        #if arch(x86_64)
        #expect(WhisperKitEngine.unavailable == .needsAppleSilicon)
        #expect(throws: TranscriptionError.needsAppleSilicon) { try WhisperKitEngine().checkAvailability() }
        #else
        #expect(WhisperKitEngine.unavailable == nil)
        #endif
    }

    /// The CLI under a profile that denies only IOSurface, as Codex's does: a clear error and exit 2, not
    /// WhisperKit's uncaught AVAudioFile exception (SIGABRT) or a generic failure.
    @Test(.enabled(if: BrowserDownloadSandbox.isAvailable))
    func transcriptionUnderASandboxWithoutIOSurfaceFailsClearly() async throws {
        let bundlePath = try #require(ProcessInfo.processInfo.arguments.first { $0.contains(".xctest/") })
        let bundleEnd = try #require(bundlePath.range(of: ".xctest/")).lowerBound
        let nokren = URL(filePath: String(bundlePath[..<bundleEnd])).deletingLastPathComponent().appending(path: "nokren")
        try #require(FileManager.default.isExecutableFile(atPath: nokren.path), "build the nokren product first (swift build)")
        let folder = FileManager.default.temporaryDirectory.appending(path: "nokren-asr-sbx-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let audio = folder.appending(path: "talk.m4a")
        try Data("x".utf8).write(to: audio)

        let profile = #"(version 1)(allow default)(deny iokit-open (iokit-user-client-class "IOSurfaceRootUserClient"))"#
        let result = try await ProcessRunner.run(BrowserDownloadSandbox.executable,
                                                 arguments: ["-p", profile, nokren.path, "transcribe", "--to", folder.path, audio.path],
                                                 environment: ProcessInfo.processInfo.environment.merging(["NOKREN_SUPPORT_FILE": folder.appending(path: "support.json").path]) { $1 })
        #expect(result.exitCode == 2, "\(result.stderrTail)")
        #expect(result.stderrTail.joined().contains("IOSurface"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["talk.m4a"])
    }
}
