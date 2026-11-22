import Foundation

/// The one place where a `JobSpec` turns into work. GUI, CLI and future integrations all go through here.
public struct JobEngine: Sendable {
    public var toolchain: @Sendable () -> Toolchain

    public init(toolchain: @escaping @Sendable () -> Toolchain = { Toolchain.discover() }) {
        self.toolchain = toolchain
    }

    public func run(_ spec: JobSpec, progress: @escaping @Sendable (JobProgress) -> Void) async throws -> JobOutcome {
        switch spec {
        case .download(let request):
            return try await Downloader(toolchain: toolchain()).run(request, progress: progress)
        case .convertImage(let request):
            try Task.checkCancellation()
            progress(JobProgress(phase: "Converting"))
            // ImageIO/libwebp encodes are not interruptible; cancellation is honoured before the file is published.
            return try ImageConverter.convert(request, checkCancellation: { try Task.checkCancellation() })
        case .convertMedia(let request):
            return try await MediaConverter(toolchain: toolchain()).run(request, progress: progress)
        case .transcribe(let request):
            return try await Transcriber(toolchain: toolchain()).run(request, progress: progress)
        case .convertDocument(let request):
            return try await DocumentConverter().run(request, progress: progress)
        case .fetchDocument(let request):
            return try await WebDocumentFetcher().run(request, progress: progress)
        case .convertArticle(let request):
            return try await ArticleConverter().run(request, progress: progress)
        }
    }
}
