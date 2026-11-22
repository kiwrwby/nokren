import ArgmaxCore
import Foundation
import PDFKit
import Testing
@testable import NokrenCore

/// Token measurements on real local PDFs with a real tokenizer: the byte-level BPE (50,257 tokens, GPT-2
/// family) that ships with the Whisper `small` model in Nokren's model store. Opt-in (NOKREN_TOKENS=1)
/// because it needs that model downloaded; no network. Prints a table and checks `TokenEstimate` stays
/// within 15% of the real count.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NOKREN_TOKENS"] == "1"), .serialized)
struct DocumentTokenTests {
    static let documents: [(name: String, path: String, question: String)] = [
        ("Fusion SDK (EN, 145 p.)", "/Applications/DaVinci Resolve.app/Contents/Resources/Developer/Fusion Fuse/Fusion Fuse Manual.pdf", "Installation"),
        ("macOS License (RU, 20 p.)", "/Library/Documentation/License.lpdf/Contents/Resources/ru.lproj/License.pdf", "Передача прав"),
        ("Xcode Acknowledgments (EN, 231 p.)", "/Applications/Xcode.app/Contents/Resources/Acknowledgments.pdf", "bluebird"),
    ]

    @Test func tokenEfficiencyAndEstimateCalibration() async throws {
        let tokenizer = try await AutoTokenizerWrapper.from(modelFolder: TranscriptionModel.folder(for: "openai_whisper-small"))
        func bpe(_ text: String) -> Int { tokenizer.encode(text: text, addSpecialTokens: false).count }
        let converter = DocumentConverter(cacheDirectory: FileManager.default.temporaryDirectory.appending(path: "nokren-token-cache", directoryHint: .isDirectory))

        var rows: [String] = ["| Document | Plain text | Markdown | Index listing | Listing + 1 section | Estimate / BPE |", "|---|---|---|---|---|---|"]
        for document in Self.documents where FileManager.default.fileExists(atPath: document.path) {
            let url = URL(filePath: document.path)
            let pdf = try #require(PDFDocument(url: url))
            let plain = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n\n")
            let package = try await converter.package(for: url, options: DocumentOptions(preset: .agent)) { _ in }
            let index = try DocumentConverter.index(in: package)
            let markdown = try String(contentsOf: package.appending(path: "document.md"), encoding: .utf8)
            // What an agent reads to find its way: the `nokren doc sections` listing.
            let listing = index.chunks.map { "\($0.id)\tpp. \($0.pages[0])–\($0.pages[1])\t~\($0.tokens) tok\t\(($0.path.isEmpty ? [$0.title] : $0.path).joined(separator: " › "))" }.joined(separator: "\n")
            let reader = DocumentReader(package: package, index: index)
            let section = index.sections.first { $0.title.localizedCaseInsensitiveContains(document.question) }
            let read = section.flatMap { reader.read(.section($0.id)) }?.markdown
                ?? index.chunks.first(where: { $0.title.localizedCaseInsensitiveContains(document.question) }).flatMap { reader.read(.chunk($0.id)) }?.markdown ?? ""

            let plainTokens = bpe(plain), markdownTokens = bpe(markdown), listingTokens = bpe(listing), readTokens = bpe(read)
            let ratio = Double(TokenEstimate.count(markdown)) / Double(markdownTokens)
            rows.append("| \(document.name) | \(plainTokens) | \(markdownTokens) (\(Self.percent(markdownTokens, of: plainTokens))) | \(listingTokens) | \(listingTokens + readTokens) (\(Self.percent(listingTokens + readTokens, of: plainTokens))) | \(String(format: "%.2f", ratio)) |")
            #expect(abs(ratio - 1) <= 0.15, "TokenEstimate off by \(ratio) on \(document.name)")
            #expect(!read.isEmpty, "no section matching \(document.question) in \(document.name)")
        }
        print(rows.joined(separator: "\n"))
    }

    static func percent(_ part: Int, of whole: Int) -> String {
        String(format: "%.0f%%", Double(part) / Double(max(whole, 1)) * 100)
    }
}
