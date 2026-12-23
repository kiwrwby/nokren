import Foundation
import PDFKit
import Vision

/// Nothing is inferred that isn't on the page: what can't be read is a warning with its page number.
public struct PDFExtractor: Sendable {
    public var options: DocumentOptions
    /// Vision requests at once for one document. 20-page scan: 1 → 3.5 s / 186 MB, 2 → 2.1 s / 252 MB, 3 → 1.6 s /
    /// 306 MB; several documents can convert at once, so memory wins.
    static let recognitionsInFlight = 2

    public init(options: DocumentOptions) {
        self.options = options
    }

    struct Line {
        var text: String
        /// Dot leaders in tables of contents are often drawn with unmapped glyphs.
        var unmappedRuns = 0
        var rect: CGRect
        var page: Int
        var table: String?
        var image: String?
        var bold = false
        /// Dominant point size from the page's attributed string; 0 when it wasn't read (the fast preset).
        var fontSize: CGFloat = 0
        /// Set from the outline or section numbering; wins over typography.
        var level: Int?
        var inFigure = false
        var height: CGFloat { rect.height }
        /// The arXiv stamp, watermarks: drawn sideways, so the line box is tall and narrow.
        var rotated: Bool { text.count >= 4 && rect.height > rect.width * 2 }
    }

    public func extract(_ url: URL, password: String? = nil, writingAssetsTo assetsDirectory: URL? = nil,
                        progress: @escaping @Sendable (JobProgress) -> Void) async throws -> ExtractedDocument {
        let name = url.lastPathComponent
        guard let document = PDFDocument(url: url) else { throw DocumentError.unreadable(name) }
        if document.isLocked {
            guard let password else { throw DocumentError.passwordRequired(name) }
            guard document.unlock(withPassword: password) else { throw DocumentError.wrongPassword(name) }
        }
        let pageCount = document.pageCount
        guard pageCount > 0 else { throw DocumentError.unreadable(name) }
        let pages = PageReader(url: url, password: password, document: document)
        var pageHeights: [CGFloat] = []
        var pageWidths: [CGFloat] = []
        var pageLabels: [String] = []

        var warnings: [DocumentWarning] = []
        var pageLines: [[Line]] = []
        var sources: [ExtractedDocument.PageSource] = []
        var links: [(page: Int, url: String, anchor: String?)] = []
        var mathPages: [Int] = []

        // Pass 1: text layer, ≈1–2 ms per page, so it runs before any OCR.
        for index in 0..<pageCount {
            try Task.checkCancellation()
            progress(JobProgress(fraction: Double(index) / Double(pageCount) * (options.runsOCR ? 0.3 : 0.9), phase: "Reading Text"))
            autoreleasepool {
                guard let page = pages.page(at: index) else {
                    pageLines.append([])
                    sources.append(.empty)
                    pageHeights.append(0)
                    pageWidths.append(0)
                    pageLabels.append(String(index + 1))
                    return
                }
                pageHeights.append(page.bounds(for: .mediaBox).height)
                pageWidths.append(page.bounds(for: .mediaBox).width)
                pageLabels.append(page.label ?? String(index + 1))
                var lines = Self.lines(of: page, number: index + 1)
                if options.detectsTables { Self.markTypography(&lines, on: page) }
                // After markTypography, which looks the lines up in PDFKit's text.
                for index in lines.indices { lines[index].text = Self.replacingPresentationForms(lines[index].text) }
                let letters = lines.reduce(0) { $0 + $1.text.unicodeScalars.filter(CharacterSet.letters.contains).count }
                let garbled = Self.looksGarbled(lines)
                if letters >= 8, !garbled {
                    pageLines.append(lines)
                    sources.append(.text)
                } else {
                    if garbled {
                        warnings.append(.init(page: index + 1, message: "The text layer looks garbled (unmapped font encoding)."))
                    }
                    pageLines.append([])
                    sources.append(.empty)
                }
                links += Self.links(on: page, number: index + 1)
                if Self.mathSymbolCount(lines) >= 4 { mathPages.append(index + 1) }
            }
        }

        // Pass 2: OCR pages without a usable text layer; look for tables on tabular-looking text pages.
        let ocrPages = sources.indices.filter { sources[$0] == .empty }
        let tablePages = options.detectsTables ? sources.indices.filter { sources[$0] == .text && Self.looksTabular(pageLines[$0]) } : []
        var ocrBlocks: [Int: [DocumentBlock]] = [:]
        var tables: [Int: [(rect: CGRect, markdown: String)]] = [:]
        let visionPages = (options.runsOCR ? ocrPages : []) + tablePages
        // Pages render one at a time (PDFKit isn't thread-safe); recognition overlaps. Results are applied in page order.
        var recognized: [Int: Result<DocumentObservation?, any Error>] = [:]
        // The first recognition can take most of a minute while Vision compiles its model.
        if let first = visionPages.first {
            progress(JobProgress(fraction: 0.3, phase: sources[first] == .empty ? "Recognizing Text" : "Finding Tables"))
        }
        try await withThrowingTaskGroup(of: (Int, Result<DocumentObservation?, any Error>).self) { group in
            var inFlight = 0
            func collect() async throws {
                guard let (index, result) = try await group.next() else { return }
                inFlight -= 1
                if case .failure(let error) = result, error is CancellationError { throw error }
                recognized[index] = result
                progress(JobProgress(fraction: 0.3 + 0.6 * Double(recognized.count) / Double(max(visionPages.count, 1)),
                                     phase: sources[index] == .empty ? "Recognizing Text" : "Finding Tables",
                                     itemIndex: recognized.count, itemCount: visionPages.count))
            }
            for index in visionPages {
                try Task.checkCancellation()
                guard let image = pages.page(at: index).flatMap(Self.render) else { continue }
                if inFlight == Self.recognitionsInFlight { try await collect() }
                group.addTask {
                    do {
                        var request = RecognizeDocumentsRequest()
                        request.textRecognitionOptions.automaticallyDetectLanguage = true
                        request.textRecognitionOptions.recognitionLanguages = [Locale.Language(identifier: "ru"), Locale.Language(identifier: "en")]
                        return (index, .success(try await request.perform(on: image).first))
                    } catch {
                        return (index, .failure(Task.isCancelled ? CancellationError() : error))
                    }
                }
                inFlight += 1
            }
            while inFlight > 0 { try await collect() }
        }
        try Task.checkCancellation()
        for index in visionPages {
            guard let result = recognized[index] else { continue }
            let observation: DocumentObservation
            switch result {
            case .failure(let error):
                warnings.append(.init(page: index + 1, message: "Page recognition failed: \(error.localizedDescription)"))
                continue
            case .success(nil):
                continue
            case .success(let found?):
                observation = found
            }
            if sources[index] == .empty {
                let blocks = Self.blocks(fromOCR: observation, page: index + 1)
                if blocks.isEmpty {
                    warnings.append(.init(page: index + 1, message: "No text found on this page, not even with OCR."))
                } else {
                    ocrBlocks[index] = blocks
                    sources[index] = .ocr
                    warnings.append(.init(page: index + 1, message: "Read with OCR; recognition errors are possible."))
                }
            } else if let page = pages.page(at: index) {
                tables[index] = observation.document.tables.compactMap { Self.nativeTable($0, page: page) }
            }
        }
        for index in ocrPages where !options.runsOCR {
            warnings.append(.init(page: index + 1, message: "No text layer and OCR is off; this page is missing from the output."))
        }

        var assets: [DocumentAsset] = []
        var assetPlacements: [Int: [PDFAssetExtractor.Placement]] = [:]
        if options.extractsImages, let assetsDirectory {
            if Self.pdfIsEncrypted(url) {
                warnings.append(.init(page: nil, message: "Figures weren't extracted: the PDF is encrypted."))
            } else {
                progress(JobProgress(fraction: 0.75, phase: "Extracting Images"))
                // Table rules are vector boxes too; a page whose table Vision did read keeps them out of the figures.
                let scanTabular = Set(tables.filter { !$0.value.isEmpty }.keys)
                let truncatedPages: [Int]
                (assets, assetPlacements, truncatedPages) = try PDFAssetExtractor(assetsDirectory: assetsDirectory)
                    .extract(url: url, pageCount: pageCount, pageAt: pages.page(at:),
                             lines: pageLines, tabular: { scanTabular.contains($0) }) { done, total in
                        progress(JobProgress(fraction: 0.75 + 0.15 * Double(done) / Double(max(total, 1)),
                                             phase: "Extracting Images", itemIndex: done + 1, itemCount: total))
                    }
                for page in truncatedPages {
                    warnings.append(.init(page: page, message: "This page draws more than the figure scan follows; some figures may be missing."))
                }
            }
        }

        // Pass 3: headers/footers, heading levels, reading order and blocks.
        progress(JobProgress(fraction: 0.92, phase: "Structuring"))
        let bodyHeight = Self.bodyLineHeight(pageLines)
        let bodySize = Self.bodyFontSize(pageLines)
        let repeated = Self.runningHeadersAndFooters(pageLines, pageHeights: pageHeights, bodyHeight: bodyHeight)
        for index in pageLines.indices {
            pageLines[index].removeAll { line in
                Self.isRunningHeader(line, repeated: repeated, pageHeight: pageHeights[index], bodyHeight: bodyHeight)
                    || (line.rotated && (line.rect.maxX < pageWidths[index] * 0.12 || line.rect.minX > pageWidths[index] * 0.88))
            }
            let figures = (assetPlacements[index] ?? []).map(\.rect)
            for line in pageLines[index].indices where figures.contains(where: { $0.contains(CGPoint(x: pageLines[index][line].rect.midX, y: pageLines[index][line].rect.midY)) }) {
                pageLines[index][line].inFigure = true
            }
        }
        let outlineEntries = Self.outline(document)
        var headings = Self.headingPlan(pageLines, bodyHeight: bodyHeight, bodySize: bodySize)
        headings.outlineTrusted = Self.applyOutline(outlineEntries, to: &pageLines)
        if headings.outlineTrusted {
            Self.applySubheadings(to: &pageLines, plan: headings)
        } else {
            Self.applyNumbering(to: &pageLines, plan: headings)
        }
        var blocks: [DocumentBlock] = []
        for index in 0..<pageCount {
            try Task.checkCancellation()
            if let ocr = ocrBlocks[index] {
                blocks += ocr
                // OCR replaced the page wholesale; its figures follow the recognized text.
                blocks += (assetPlacements[index] ?? []).map { DocumentBlock(kind: .image, text: $0.file, page: index + 1) }
                continue
            }
            // Running headers and bare page numbers go only from the margins, where they were counted; in the body the
            // same text is content. The repeat key folds digits, so a footer of bare page numbers would match every number.
            let lines = pageLines[index].filter { line in
                !(Self.isMarginLine(line, pageHeight: pageHeights[index], bodyHeight: bodyHeight) && Self.isPageNumber(line.text))
                    && !Self.isFolio(line, pageNumber: index + 1, label: pageLabels[index], pageHeight: pageHeights[index], bodyHeight: bodyHeight)
            }
            // A table replaces the text lines under it and takes their place in reading order.
            let pageTables = tables[index] ?? []
            var kept = lines.filter { line in !pageTables.contains { $0.rect.insetBy(dx: -2, dy: -2).contains(CGPoint(x: line.rect.midX, y: line.rect.midY)) } }
            kept += pageTables.map { Line(text: "", rect: $0.rect, page: index + 1, table: $0.markdown) }
            kept += (assetPlacements[index] ?? []).map { Line(text: "", rect: $0.rect, page: index + 1, image: $0.file) }
            blocks += Self.blocks(from: Self.readingOrder(kept), bodyHeight: bodyHeight, headings: headings)
            if !pageTables.isEmpty {
                warnings.append(.init(page: index + 1, message: "Table structure was detected from the rendered page; check merged or empty cells against the page."))
            }
        }

        // The title can be an outline entry itself, so the top level may be unused.
        if let top = blocks.compactMap({ $0.kind == .heading ? $0.level : nil }).min(), top > 1 {
            for index in blocks.indices where blocks[index].kind == .heading { blocks[index].level! -= top - 1 }
        }

        var unplaced: [DocumentLink] = []
        for link in links {
            let target = link.url.replacing("(", with: "%28").replacing(")", with: "%29").replacing(" ", with: "%20")
            if let anchor = link.anchor, anchor.count >= 4, !anchor.contains("["), !anchor.contains("]"),
               let at = blocks.firstIndex(where: { $0.page == link.page && $0.kind != .table && Self.wordRange(of: anchor, in: $0.text) != nil }),
               let range = Self.wordRange(of: anchor, in: blocks[at].text) {
                blocks[at].text.replaceSubrange(range, with: "[\(anchor)](\(target))")
            } else {
                unplaced.append(DocumentLink(page: link.page, url: link.url, text: link.anchor))
            }
        }
        for page in mathPages {
            warnings.append(.init(page: page, message: "Mathematical notation is kept as extracted text; sub- and superscripts and layout may be flattened."))
        }
        if blocks.isEmpty {
            if !options.runsOCR, !ocrPages.isEmpty { throw DocumentError.noTextLayer(name) }
            warnings.append(.init(page: nil, message: "No text was found in the document."))
        }

        let metadata = Self.metadata(document)
        return ExtractedDocument(
            title: metadata["title"],
            metadata: metadata,
            pageCount: pageCount,
            pageSources: sources,
            outline: outlineEntries,
            blocks: blocks,
            links: unplaced,
            warnings: warnings.sorted { ($0.page ?? 0, $0.message) < ($1.page ?? 0, $1.message) },
            assets: assets,
            assetsDirectory: assets.isEmpty ? nil : assetsDirectory
        )
    }

    /// CGPDF has no unlock API: any /Encrypt means no figures, even when PDFKit opened the file.
    static func pdfIsEncrypted(_ url: URL) -> Bool {
        CGPDFDocument(url as CFURL)?.isEncrypted == true
    }

    /// Lines are matched in order, so repeated phrases map to the right occurrence. PDFKit substitutes many embedded
    /// fonts (Type 1 comes back as Helvetica), so bold is often lost; sizes survive.
    static func markTypography(_ lines: inout [Line], on page: PDFPage) {
        guard let attributed = page.attributedString, attributed.length > 0 else { return }
        var text = ""
        var bold: [Bool] = []
        var sizes: [CGFloat] = []
        var lastWasSpace = true
        attributed.enumerateAttribute(.font, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
            let font = value as? NSFont
            let isBold = font?.fontDescriptor.symbolicTraits.contains(.bold) ?? false
            let size = ((font?.pointSize ?? 0) * 2).rounded() / 2
            for character in (attributed.string as NSString).substring(with: range) {
                if character.isWhitespace || character.isNewline {
                    if !lastWasSpace { text.append(" "); bold.append(isBold); sizes.append(0) }
                    lastWasSpace = true
                } else if character != "\u{FFFD}", character != "\u{00AD}" {
                    text.append(character)
                    bold.append(isBold)
                    sizes.append(size)
                    lastWasSpace = false
                }
            }
        }
        let characters = Array(text)
        var cursor = 0
        for index in lines.indices {
            let needle = Array(lines[index].text)
            guard needle.count >= 2, let start = find(needle, in: characters, from: cursor) ?? find(needle, in: characters, from: 0) else { continue }
            let flags = bold[start..<(start + needle.count)]
            lines[index].bold = flags.filter { $0 }.count >= needle.count * 9 / 10
            var counts: [CGFloat: Int] = [:]
            for size in sizes[start..<(start + needle.count)] where size > 0 { counts[size, default: 0] += 1 }
            lines[index].fontSize = counts.max { $0.value < $1.value }?.key ?? 0
            cursor = start + needle.count
        }
    }

    private static func find(_ needle: [Character], in haystack: [Character], from start: Int) -> Int? {
        guard needle.count <= haystack.count, start <= haystack.count - needle.count else { return nil }
        var position = start
        while position <= haystack.count - needle.count {
            if haystack[position] == needle[0], haystack[position..<(position + needle.count)].elementsEqual(needle) { return position }
            position += 1
        }
        return nil
    }

    /// PDFDocument keeps every page it has parsed until it is released: 1.6 GB for a 4,351-page manual.
    /// Reopening it every 200 pages keeps the peak near 110 MB and is no slower.
    final class PageReader {
        private let url: URL
        private let password: String?
        private var document: PDFDocument
        private var served = 0

        init(url: URL, password: String?, document: PDFDocument) {
            self.url = url
            self.password = password
            self.document = document
        }

        func page(at index: Int) -> PDFPage? {
            served += 1
            if served % 200 == 0, let fresh = PDFDocument(url: url) {
                if fresh.isLocked, let password { _ = fresh.unlock(withPassword: password) }
                document = fresh
            }
            return document.page(at: index)
        }
    }

    static func wordRange(of anchor: String, in text: String) -> Range<String.Index>? {
        var searchStart = text.startIndex
        while let range = text.range(of: anchor, range: searchStart..<text.endIndex) {
            let before = range.lowerBound > text.startIndex ? text[text.index(before: range.lowerBound)] : " "
            let after = range.upperBound < text.endIndex ? text[range.upperBound] : " "
            let insideLink = text[..<range.lowerBound].filter { $0 == "[" }.count > text[..<range.lowerBound].filter { $0 == "]" }.count
            if !before.isLetter, !before.isNumber, !after.isLetter, !after.isNumber, before != "[", !insideLink { return range }
            searchStart = range.upperBound
        }
        return nil
    }

    // MARK: Text layer

    static func lines(of page: PDFPage, number: Int) -> [Line] {
        guard let selection = page.selection(for: page.bounds(for: .mediaBox)) else { return [] }
        return selection.selectionsByLine().compactMap { line in
            let text = (line.string ?? "").replacing("\u{00AD}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rect = line.bounds(for: page)
            guard !text.isEmpty, rect.height > 0 else { return nil }
            let (clean, runs) = removingUnmappedRuns(text)
            return Line(text: collapsingWhitespace(clean), unmappedRuns: runs, rect: rect, page: number)
        }
    }

    // Hot paths run per line (200k+ lines in a 4,000-page manual); Swift regex literals are compiled on
    // every evaluation, so these use plain string code or a cheap first-character check before any regex.

    static func collapsingWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Many PDFs map glyphs to presentation forms ("ﬁ", "ﻋ"); a search for the word would miss them.
    static func replacingPresentationForms(_ text: String) -> String {
        // U+F000…U+FFFF start with this byte in UTF-8.
        guard text.utf8.contains(0xEF) else { return text }
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            // Ligatures and contextual letters; not the Arabic word signs (U+FDF0…), which are typed as they are.
            case 0xFB00...0xFDCF, 0xFE70...0xFEFC: result.append(contentsOf: String(scalar).precomposedStringWithCompatibilityMapping.unicodeScalars)
            default: result.append(scalar)
            }
        }
        return String(result)
    }

    static func removingUnmappedRuns(_ text: String) -> (String, Int) {
        guard text.contains("\u{FFFD}") else { return (text, 0) }
        var result = ""
        var runs = 0
        var inRun = false
        for character in text {
            if character == "\u{FFFD}" {
                if !inRun { runs += 1; result.append(" ") }
                inRun = true
            } else {
                result.append(character)
                inRun = false
            }
        }
        return (result, runs)
    }

    /// One unmapped run per line (a dot leader) is fine; one per few letters means the text is lost.
    static func looksGarbled(_ lines: [Line]) -> Bool {
        var privateUse = 0, letters = 0, runs = 0
        for line in lines {
            runs += line.unmappedRuns
            for scalar in line.text.unicodeScalars where !scalar.properties.isWhitespace {
                if (0xE000...0xF8FF).contains(scalar.value) { privateUse += 1 } else if scalar.properties.isAlphabetic { letters += 1 }
            }
        }
        return Double(privateUse) > Double(letters) * 0.25 || Double(runs) > Double(letters) / 5
    }

    static func mathSymbolCount(_ lines: [Line]) -> Int {
        let math = Set("∑∏∫∮√∞≤≥≈≠±∓∂∇∈∉⊂⊆⊃∪∩∀∃→⇒⇔×÷∝")
        return lines.reduce(0) { $0 + $1.text.filter(math.contains).count }
    }

    static func links(on page: PDFPage, number: Int) -> [(page: Int, url: String, anchor: String?)] {
        page.annotations.compactMap { annotation in
            guard let url = annotation.url ?? (annotation.action as? PDFActionURL)?.url,
                  let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return nil }
            let anchor = page.selection(for: annotation.bounds)?.string.map { replacingPresentationForms(collapsingWhitespace($0)) }
            return (number, url.absoluteString, anchor?.isEmpty == false ? anchor : nil)
        }
    }

    // MARK: Running headers and footers

    static func repeatKey(_ line: Line) -> String {
        var key = ""
        var inDigits = false
        for character in line.text.lowercased() {
            if character.isNumber {
                if !inDigits { key.append("#") }
                inDigits = true
            } else {
                key.append(character)
                inDigits = false
            }
        }
        return key
    }

    /// Headings ("Chapter 3" at the top of a chapter's first page) are larger and never count.
    static func isMarginLine(_ line: Line, pageHeight: CGFloat, bodyHeight: CGFloat) -> Bool {
        line.height <= bodyHeight * 1.15 && (line.rect.minY < pageHeight * 0.08 || line.rect.maxY > pageHeight * 0.92)
    }

    /// A larger margin line counts only by its exact text, so "Chapter 3" and "Chapter 4" stay headings.
    static func runningKey(_ line: Line, pageHeight: CGFloat, bodyHeight: CGFloat) -> String? {
        guard line.rect.minY < pageHeight * 0.08 || line.rect.maxY > pageHeight * 0.92 else { return nil }
        return isMarginLine(line, pageHeight: pageHeight, bodyHeight: bodyHeight) ? repeatKey(line) : "=" + line.text.lowercased()
    }

    static func isRunningHeader(_ line: Line, repeated: Set<String>, pageHeight: CGFloat, bodyHeight: CGFloat) -> Bool {
        runningKey(line, pageHeight: pageHeight, bodyHeight: bodyHeight).map(repeated.contains) ?? false
    }

    static func runningHeadersAndFooters(_ pages: [[Line]], pageHeights: [CGFloat], bodyHeight: CGFloat) -> Set<String> {
        let textPages = pages.filter { !$0.isEmpty }.count
        guard textPages >= 3 else { return [] }
        var counts: [String: Int] = [:]
        for (index, lines) in pages.enumerated() {
            let height = pageHeights[index]
            var seen = Set<String>()
            for line in lines {
                if let key = runningKey(line, pageHeight: height, bodyHeight: bodyHeight) { seen.insert(key) }
            }
            for key in seen { counts[key, default: 0] += 1 }
        }
        let threshold = max(3, Int(Double(textPages) * 0.1))
        return Set(counts.filter { $0.value >= threshold }.keys)
    }

    /// A running footer whose chapter part changes too often to count as repeated.
    static func isFolio(_ line: Line, pageNumber: Int, label: String, pageHeight: CGFloat, bodyHeight: CGFloat) -> Bool {
        guard isMarginLine(line, pageHeight: pageHeight, bodyHeight: bodyHeight), line.text.count <= 80 else { return false }
        let tokens = line.text.split(whereSeparator: { $0.isWhitespace || $0 == "|" || $0 == "·" })
        guard let first = tokens.first, let last = tokens.last else { return false }
        return [String(pageNumber), label].contains { $0 == first || $0 == last }
    }

    static func isPageNumber(_ text: String) -> Bool {
        guard text.count <= 24, text.contains(where: \.isNumber) else { return false }
        return text.wholeMatch(of: /(?i)(page|стр\.?|страница)?\s*[-–—]?\s*\d{1,5}\s*([-–—]|(of|из|\/)\s*\d{1,5})?\s*/) != nil
    }

    // MARK: Headings

    static func bodyLineHeight(_ pages: [[Line]]) -> CGFloat {
        var weighted: [(CGFloat, Int)] = pages.flatMap { $0.map { (($0.height * 2).rounded() / 2, $0.text.count) } }
        guard !weighted.isEmpty else { return 12 }
        weighted.sort { $0.0 < $1.0 }
        let half = weighted.reduce(0) { $0 + $1.1 } / 2
        var running = 0
        for (height, count) in weighted {
            running += count
            if running >= half { return height }
        }
        return weighted.last!.0
    }

    /// Character-weighted median point size; 0 when no line has one.
    static func bodyFontSize(_ pages: [[Line]]) -> CGFloat {
        var weighted = pages.joined().filter { $0.fontSize > 0 }.map { ($0.fontSize, $0.text.count) }
        guard !weighted.isEmpty else { return 0 }
        weighted.sort { $0.0 < $1.0 }
        let half = weighted.reduce(0) { $0 + $1.1 } / 2
        var running = 0
        for (size, count) in weighted {
            running += count
            if running >= half { return size }
        }
        return weighted.last!.0
    }

    struct HeadingPlan {
        var bodyHeight: CGFloat
        var bodySize: CGFloat
        var levels: [CGFloat: Int] = [:]
        var titleSize: CGFloat?
        /// The outline matched the text: its entries are the headings, typography only finds the title.
        var outlineTrusted = false

        /// Point size when the page's fonts were read; line heights grow with formulas and sub- and superscripts.
        func sizeKey(_ line: Line) -> CGFloat {
            line.fontSize > 0 && bodySize > 0 ? line.fontSize : line.height.rounded()
        }

        func isLarger(_ line: Line, by factor: CGFloat = 1.15) -> Bool {
            line.fontSize > 0 && bodySize > 0 ? line.fontSize >= bodySize * factor : line.height >= bodyHeight * (factor + 0.15)
        }

        func isCandidate(_ line: Line) -> Bool {
            isLarger(line) && !line.rotated && !line.inFigure && line.text.count <= 150
                && line.text.count(where: \.isLetter) >= 3 && !line.text.hasSuffix(",")
                && bulletMarker(line.text) == nil && !isLeader(line.text)
        }

        var offset: Int { titleSize == nil ? 0 : 1 }
    }

    /// One-off sizes (a cover title) take the level of the nearest ranked size below, so a cover doesn't push
    /// every section down.
    static func headingPlan(_ pages: [[Line]], bodyHeight: CGFloat, bodySize: CGFloat) -> HeadingPlan {
        var plan = HeadingPlan(bodyHeight: bodyHeight, bodySize: bodySize)
        // Counted per run of consecutive lines, so a title wrapped onto two lines is used once.
        var counts: [CGFloat: Int] = [:]
        var early: [CGFloat: Int] = [:]
        for lines in pages {
            var previous: CGFloat?
            for line in lines {
                guard plan.isCandidate(line) else { previous = nil; continue }
                let size = plan.sizeKey(line)
                if size != previous {
                    counts[size, default: 0] += 1
                    if line.page <= 2 { early[size, default: 0] += 1 }
                }
                previous = size
            }
        }
        // The largest size on the first two pages, used once there, is the document's title: level 1 on its own.
        if let largest = early.keys.max(), early[largest] == 1 { plan.titleSize = largest }
        let rest = counts.filter { $0.key != plan.titleSize }
        // Short documents use each heading size once or twice; then every size ranks.
        let threshold = min(3, rest.values.max() ?? 1)
        let ranked = rest.filter { $0.value >= threshold }.keys.sorted(by: >)
        if let title = plan.titleSize { plan.levels[title] = 1 }
        for size in rest.keys {
            plan.levels[size] = min(max(ranked.count { $0 > size } + (ranked.contains(size) ? 1 : 0), 1) + plan.offset, 6)
        }
        return plan
    }

    /// Dot leaders of a table of contents line.
    static func isLeader(_ text: String) -> Bool {
        text.contains("....") || text.contains(". . .") || text.contains("…")
    }

    /// "3.2.1 Scaled Dot-Product Attention" → [3, 2, 1]; an appendix letter counts from 1 000 ("A.1" → [1001, 1]).
    static func sectionNumber(_ text: String, bareLetter: Bool = false) -> [Int]? {
        guard let first = text.first, first.isNumber || first.isUppercase,
              let match = text.prefixMatch(of: /(?:Appendix\s+)?([A-Z]|\d{1,2})((?:\.\d{1,2})*)\.?\s+\S/) else { return nil }
        let head = String(match.1)
        // A bare capital is a word ("A Study of…") unless "Appendix" or a dot marks it, or the caller knows the
        // numbered sections are over.
        if head.first!.isLetter, !bareLetter, !text.hasPrefix("Appendix"), text.dropFirst().first != "." { return nil }
        let lead = Int(head) ?? (head.unicodeScalars.first.map { Int($0.value) - 64 + 1_000 } ?? 0)
        return [lead] + match.2.split(separator: ".").compactMap { Int($0) }
    }

    /// Outlines often drop the section number the page prints ("Introduction" for "1 Introduction").
    static func normalizedTitle(_ text: String) -> String {
        var text = Substring(text)
        if sectionNumber(String(text)) != nil, let space = text.firstIndex(where: \.isWhitespace) { text = text[space...] }
        return String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " })
            .split(separator: " ").joined(separator: " ")
    }

    /// Marks the lines that start each outline entry on its page. Trusted when most entries are found: then the
    /// author's bookmarks are the structure, and numbering and font sizes only find the title.
    static func applyOutline(_ outline: [DocumentOutlineEntry], to pages: inout [[Line]]) -> Bool {
        guard outline.count >= 3 else { return false }
        var found = 0
        for entry in outline {
            let wanted = normalizedTitle(entry.title)
            guard wanted.count >= 3, let page = entry.page else { continue }
            search: for index in [page - 1, page] where pages.indices.contains(index) {
                for (position, line) in pages[index].enumerated() where line.level == nil && !line.rotated && !isLeader(line.text) {
                    let text = normalizedTitle(line.text)
                    guard !text.isEmpty, wanted.hasPrefix(text), text.count * 3 >= min(wanted.count, 24) else { continue }
                    // A title wrapped onto following lines.
                    var joined = text, last = position
                    while joined != wanted, last + 1 < pages[index].count {
                        let next = normalizedTitle(pages[index][last + 1].text)
                        guard !next.isEmpty, wanted.hasPrefix(joined + " " + next) else { break }
                        joined += " " + next
                        last += 1
                    }
                    guard joined == wanted else { continue }
                    for marked in position...last { pages[index][marked].level = entry.level }
                    found += 1
                    break search
                }
            }
        }
        return found * 2 >= outline.count
    }

    /// Outlines often stop above the smallest headings. A larger line below an outline heading in a smaller size is
    /// its subheading; one in the same or a larger size (a notice, a figure label) isn't.
    static func applySubheadings(to pages: inout [[Line]], plan: HeadingPlan) {
        var parent: (level: Int, size: CGFloat)?
        for index in pages.indices {
            pages[index] = readingOrder(pages[index])
            for position in pages[index].indices {
                let line = pages[index][position]
                if let level = line.level {
                    parent = (level, plan.sizeKey(line))
                } else if let parent, plan.isCandidate(line), plan.sizeKey(line) < parent.size, plan.sizeKey(line) != plan.titleSize {
                    pages[index][position].level = min(parent.level + 1, 6)
                }
            }
        }
    }

    /// Without a usable outline, numbered lines become headings when the numbers continue the document's
    /// sequence (2.1 after 2, 3 after 2.4): a table row or a list starting with a number doesn't.
    static func applyNumbering(to pages: inout [[Line]], plan: HeadingPlan) {
        var last: [Int]?
        func follows(_ number: [Int], after last: [Int]?) -> Bool {
            guard let last else { return number.count == 1 || number.last! <= 1 }
            let depth = number.count
            if depth <= last.count { return Array(number.dropLast()) == Array(last.prefix(depth - 1)) && number[depth - 1] == last[depth - 1] + 1 }
            return depth == last.count + 1 && Array(number.dropLast()) == last && number.last == 1
        }
        for index in pages.indices {
            // The extractor orders each page again later; numbers have to be read in reading order here.
            pages[index] = readingOrder(pages[index])
            for position in pages[index].indices {
                let line = pages[index][position]
                let typographic = plan.isLarger(line, by: 1.05) && line.text.count(where: \.isLetter) >= 3
                guard !line.inFigure, !line.rotated, line.text.count <= 90, !line.text.hasSuffix("."), !isLeader(line.text),
                      let number = sectionNumber(line.text, bareLetter: typographic && last != nil) else { continue }
                // An appendix ("A Proofs", "B.2 Ablations") starts its own sequence.
                let previous = number[0] >= 1_000 && last.map({ $0[0] < 1_000 }) ?? true ? (number.count == 1 ? nil : [number[0]]) : last
                let bodySized = line.fontSize == 0 || plan.bodySize == 0 || line.fontSize >= plan.bodySize * 0.97
                guard follows(number, after: previous), typographic || (number.count >= 2 && bodySized) else { continue }
                pages[index][position].level = number.count
                last = number
            }
        }
    }

    // MARK: Reading order

    static func readingOrder(_ lines: [Line]) -> [Line] {
        // Baselines quantized to 2 pt so the comparison is a strict weak ordering.
        let sorted = lines.sorted { a, b in
            let ya = (a.rect.maxY / 2).rounded(), yb = (b.rect.maxY / 2).rounded()
            return ya != yb ? ya > yb : a.rect.minX < b.rect.minX
        }
        guard let gutter = gutter(sorted) else { return sorted }
        var ordered: [Line] = [], left: [Line] = [], right: [Line] = []
        func flush() {
            ordered += left + right
            left.removeAll()
            right.removeAll()
        }
        for line in sorted {
            if line.rect.maxX <= gutter + 1 {
                left.append(line)
            } else if line.rect.minX >= gutter - 1 {
                right.append(line)
            } else {
                flush()
                ordered.append(line)
            }
        }
        flush()
        return ordered
    }

    /// A few crossing lines are allowed (a title, the last line of an abstract); they become band breaks in
    /// `readingOrder`.
    static func gutter(_ lines: [Line]) -> CGFloat? {
        guard let left = lines.map(\.rect.minX).min(), let right = lines.map(\.rect.maxX).max(), right - left > 100 else { return nil }
        let width = right - left
        let narrow = lines.filter { $0.rect.width < width * 0.6 }
        guard narrow.count >= 6 else { return nil }
        let tolerated = max(2, narrow.count / 15)
        var best: (x: CGFloat, run: CGFloat)?
        var runStart: CGFloat?
        var x = left + width * 0.3
        while x <= left + width * 0.7 {
            let crossing = narrow.count { $0.rect.minX < x && $0.rect.maxX > x } > tolerated
            if !crossing {
                if runStart == nil { runStart = x }
                let run = x - runStart!
                if best == nil || run > best!.run { best = ((runStart! + x) / 2, run) }
            } else {
                runStart = nil
            }
            x += 2
        }
        guard let best, best.run >= 4 else { return nil }
        let leftSide = narrow.filter { $0.rect.maxX <= best.x }
        let rightSide = narrow.filter { $0.rect.minX >= best.x }
        guard leftSide.count >= 3, rightSide.count >= 3,
              let top = leftSide.map(\.rect.maxY).max(), let bottom = leftSide.map(\.rect.minY).min() else { return nil }
        // Side by side, not a margin note or a right-aligned date: most right-side lines sit level with left-side text.
        let level = rightSide.count { $0.rect.midY <= top && $0.rect.midY >= bottom }
        return level * 2 >= rightSide.count ? best.x : nil
    }

    // MARK: Blocks

    static func bulletMarker(_ text: String) -> (ordered: Bool, body: String)? {
        guard let first = text.first, "•◦▪▫●○■□‣⁃∙·–—-*".contains(first) || first.isNumber || first.isLetter else { return nil }
        if first.isLetter, text.dropFirst().first.map({ ".)".contains($0) }) != true { return nil }
        if let match = text.prefixMatch(of: /[•◦▪▫●○■□‣⁃∙·–—\-\*]\s+/) {
            return (false, String(text[match.range.upperBound...]))
        }
        // Ordered items keep their own number ("3)", "b."): renumbering would change the reference.
        if let match = text.prefixMatch(of: /(\d{1,3}|[a-zа-я])[.)]\s+/), text.count > match.0.count + 1 {
            return (true, text)
        }
        return nil
    }

    static func isBoldHeading(_ line: Line, bodyHeight: CGFloat) -> Bool {
        line.bold && !line.inFigure && !line.rotated && line.height < bodyHeight * 1.3 && line.text.count <= 120 && line.text.contains(where: \.isLetter)
            && !line.text.hasSuffix(",") && !line.text.hasSuffix(":") && line.text.first.map({ !"•◦▪●–—-*".contains($0) }) ?? false
    }

    static func blocks(from lines: [Line], bodyHeight: CGFloat, headings: HeadingPlan) -> [DocumentBlock] {
        let boldLevel = min((headings.levels.values.max() ?? 1) + 1, 6)
        var blocks: [DocumentBlock] = []
        var current: (kind: DocumentBlock.Kind, level: Int?, ordered: Bool?, text: String, last: Line, indent: CGFloat)?
        // Headings found by bold alone, the only ones that can turn out to be emphasis.
        var currentIsBold = false
        var boldBlocks = Set<Int>()

        func finish() {
            if let item = current {
                if currentIsBold { boldBlocks.insert(blocks.count) }
                // A run of bold lines that long is an emphasized paragraph (a licence disclaimer), not a title.
                let kind: DocumentBlock.Kind = item.kind == .heading && item.text.count > 160 ? .paragraph : item.kind
                blocks.append(DocumentBlock(kind: kind, level: kind == .heading ? item.level : nil, ordered: item.ordered,
                                            text: escape(item.text, kind: kind), page: item.last.page))
            }
            current = nil
            currentIsBold = false
        }

        for line in lines {
            if let table = line.table {
                finish()
                blocks.append(DocumentBlock(kind: .table, text: table, page: line.page))
                continue
            }
            if let image = line.image {
                finish()
                blocks.append(DocumentBlock(kind: .image, text: image, page: line.page))
                continue
            }
            let level: Int? = if let explicit = line.level {
                min(explicit + headings.offset, 6)
            } else if headings.isCandidate(line), !headings.outlineTrusted || headings.sizeKey(line) == headings.titleSize {
                headings.levels[headings.sizeKey(line)] ?? 6
            } else {
                nil
            }
            if let level {
                if let item = current, item.kind == .heading, item.level == level, line.rect.maxY > item.last.rect.minY - line.height {
                    current!.text = join(current!.text, line.text)
                    current!.last = line
                } else {
                    finish()
                    current = (.heading, level, nil, line.text, line, line.rect.minX)
                }
                continue
            }
            if !headings.outlineTrusted, isBoldHeading(line, bodyHeight: bodyHeight) {
                if let item = current, item.kind == .heading, item.level == boldLevel, line.rect.maxY > item.last.rect.minY - line.height * 1.2 {
                    current!.text = join(current!.text, line.text)
                    current!.last = line
                } else {
                    finish()
                    current = (.heading, boldLevel, nil, line.text, line, line.rect.minX)
                    currentIsBold = true
                }
                continue
            }
            if let bullet = bulletMarker(line.text) {
                finish()
                current = (.listItem, nil, bullet.ordered, bullet.body, line, line.rect.minX)
                continue
            }
            if var item = current, item.kind != .heading, continues(item.last, with: line, kind: item.kind, indent: item.indent) {
                item.text = join(item.text, line.text)
                item.last = line
                current = item
                continue
            }
            finish()
            current = (.paragraph, nil, nil, line.text, line, line.rect.minX)
        }
        finish()
        // Bold that runs into a lowercase continuation was emphasis inside a sentence, not a heading.
        var merged: [DocumentBlock] = []
        var lastIsBold = false
        for (index, block) in blocks.enumerated() {
            if block.kind == .paragraph, block.text.first?.isLowercase == true, lastIsBold, let last = merged.last, last.page == block.page {
                merged[merged.count - 1] = DocumentBlock(kind: .paragraph, text: join(last.text, block.text), page: block.page)
                lastIsBold = false
            } else {
                merged.append(block)
                lastIsBold = boldBlocks.contains(index)
            }
        }
        return merged
    }

    static func continues(_ previous: Line, with line: Line, kind: DocumentBlock.Kind, indent: CGFloat) -> Bool {
        let sameColumn = line.rect.minX < previous.rect.maxX && line.rect.maxX > previous.rect.minX
        let gap = previous.rect.minY - line.rect.maxY
        if sameColumn, gap >= -line.height * 0.5, gap <= max(previous.height, line.height) * 0.9 {
            if kind == .listItem { return line.rect.minX > indent + 2 }
            let firstLineIndent = line.rect.minX - previous.rect.minX > line.height * 0.8
            let ended = previous.text.last.map { ".!?:;".contains($0) } ?? false
            let short = previous.rect.width < line.rect.width * 0.7
            return !firstLineIndent && !(ended && short)
        }
        if !sameColumn, kind == .paragraph, let last = previous.text.last, !".!?:;".contains(last), line.text.first?.isLowercase == true {
            return true
        }
        return false
    }

    /// A line-end hyphen is kept: a compound ("well-known", "из-за") can't be told from a hyphenated word without
    /// a dictionary.
    static func join(_ text: String, _ next: String) -> String {
        if text.hasSuffix("-"), text.dropLast().last?.isLetter == true, next.first?.isLetter == true {
            return text + next
        }
        if let last = text.unicodeScalars.last, let first = next.unicodeScalars.first, isUnspaced(last), isUnspaced(first) { return text + next }
        return text + " " + next
    }

    /// Chinese and Japanese are written without spaces, so a line break isn't one either. Korean has them.
    private static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x2E80...0x2FDF, 0x3000...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF01...0xFF9F, 0x20000...0x3FFFF: true
        default: false
        }
    }

    private static func unwrapped(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.reduce("") { $0.isEmpty ? $1 : join($0, $1) }
    }

    static func escape(_ text: String, kind: DocumentBlock.Kind) -> String {
        var text = text
        for (character, replacement) in [("\\", "\\\\"), ("*", "\\*"), ("`", "\\`"), ("_", "\\_")] where text.contains(character) {
            // Intraword underscores (snake_case) can't start emphasis; only escape them at word edges.
            if character == "_" {
                let characters = Array(text)
                var escaped = ""
                for (index, character) in characters.enumerated() {
                    let wordBefore = index > 0 && (characters[index - 1].isLetter || characters[index - 1].isNumber)
                    let wordAfter = index + 1 < characters.count && (characters[index + 1].isLetter || characters[index + 1].isNumber)
                    if character == "_", !(wordBefore && wordAfter) { escaped.append("\\") }
                    escaped.append(character)
                }
                text = escaped
            } else {
                text = text.replacing(character, with: replacement)
            }
        }
        if text.contains("<") { text = text.replacing(/<(?=[A-Za-z\/!?])/, with: "&lt;") }
        guard kind != .table, let first = text.first else { return text }
        if "#>+|[=~".contains(first)
            || (first == "-" && (text.count == 1 || text.dropFirst().first.map { $0 == " " || $0 == "-" } == true))
            || (kind == .paragraph && first.isNumber && text.prefixMatch(of: /\d+[.)](\s|$)/) != nil) {
            text = "\\" + text
        }
        return text
    }

    // MARK: Vision

    static func render(_ page: PDFPage) -> CGImage? {
        let box = page.bounds(for: .mediaBox)
        // ~2400 px on the long side: enough for 8 pt text, bounded memory for poster-sized pages.
        let scale = min(4, 2400 / max(box.width, box.height, 1))
        let width = Int(box.width * scale), height = Int(box.height * scale)
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        page.draw(with: .mediaBox, to: context)
        return context.makeImage()
    }

    static func looksTabular(_ lines: [Line]) -> Bool {
        // A caption finds tables the layout can't: monospace columns come back as one line, icon cells as none.
        if lines.contains(where: { ($0.text.hasPrefix("Table ") || $0.text.hasPrefix("Таблица ")) && $0.text.split(separator: " ").dropFirst().first?.first?.isNumber == true }) {
            return true
        }
        func column(_ line: Line) -> Int { Int((line.rect.minX / 8).rounded()) }
        // Rows by vertical overlap: an icon cell is centred on its label's first line, not on the label's middle.
        var rows: [[Line]] = []
        for line in lines.sorted(by: { $0.rect.midY > $1.rect.midY }) {
            if let anchor = rows.last?.first,
               min(anchor.rect.maxY, line.rect.maxY) - max(anchor.rect.minY, line.rect.minY) >= min(anchor.rect.height, line.rect.height) / 2 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        var shapes: [[Int]: Int] = [:]
        // "Alpha | 10" is a table row under a "Name | Value" header, and a line of a table of contents without one.
        var headers: Set<[Int]> = []
        var numbered: [[Int]: Int] = [:]
        for row in rows where row.count >= 2 {
            let cells = row.sorted { $0.rect.minX < $1.rect.minX }
            let first = cells[0]
            let short = first.text.count <= 40
            let starts = Set(cells.map(column)).sorted()
            let numericTail = row.count == 2 && cells[1].text.allSatisfy(\.isNumber)
            // PDFKit often hands a list's bullet over as its own line beside the item: a list, not a 2-column table.
            let marker = row.count == 2 && first.text.count <= 3
                && (first.text.allSatisfy { "•◦▪▫●○■□‣⁃∙·–—-*".contains($0) } || first.text.wholeMatch(of: /\d{1,2}[.)]|[a-z][.)]/) != nil)
            guard row.count >= 3 || short, !marker else { continue }
            if numericTail {
                if headers.contains(starts) { numbered[starts, default: 0] += 1 }
                continue
            }
            shapes[starts, default: 0] += 1
            // "Preface | ix" is a line of contents too.
            if !cells[1].text.allSatisfy({ "ivxlc".contains($0) }) { headers.insert(starts) }
        }
        return shapes.contains { $0.value + numbered[$0.key, default: 0] >= 3 }
    }

    static func nativeTable(_ table: DocumentObservation.Container.Table, page: PDFPage) -> (rect: CGRect, markdown: String)? {
        let box = page.bounds(for: .mediaBox)
        func pageRect(_ region: NormalizedRegion) -> CGRect {
            let r = region.boundingBox.cgRect
            return CGRect(x: box.minX + r.minX * box.width, y: box.minY + r.minY * box.height, width: r.width * box.width, height: r.height * box.height)
        }
        var grid = table.rows.map { row in
            row.indices.map { column -> String in
                let cell = row[column]
                let rect = pageRect(cell.content.boundingRegion)
                let selected = page.selection(for: rect)?.string ?? cell.content.text.transcript
                let text = completedCell(selected, read: cell.content.text.transcript) {
                    let right = column + 1 < row.count ? pageRect(row[column + 1].content.boundingRegion).minX : box.maxX
                    return page.selection(for: CGRect(x: rect.minX, y: rect.minY, width: max(rect.width, right - rect.minX), height: rect.height))?.string
                }
                return replacingPresentationForms(collapsingWhitespace(removingUnmappedRuns(text).0))
            }
        }
        // Vision can add a column with nothing in it past the last one; that one goes. A column that is mostly empty means
        // it split something that isn't a grid; keep the text lines.
        var columns: [Int] = []
        for column in 0..<(grid.map(\.count).max() ?? 0) {
            let filled = grid.count { column < $0.count && !$0[column].isEmpty }
            if filled == 0 { continue }
            if filled * 2 < grid.count { return nil }
            columns.append(column)
        }
        grid = grid.map { row in columns.map { $0 < row.count ? row[$0] : "" } }
        guard let markdown = markdownTable(grid) else { return nil }
        return (pageRect(table.boundingRegion), markdown)
    }

    /// Vision can cut a cell's last glyphs off ("85.0 / 8"). When its reading runs on, the cell is widened to its
    /// neighbour, and the wider text is kept only if that reading confirms it.
    static func completedCell(_ selected: String, read: String, widened: () -> String?) -> String {
        func letters(_ text: String) -> String { String(text.unicodeScalars.filter { $0.properties.isAlphabetic || $0.properties.numericType != nil }) }
        let reading = letters(read), have = letters(selected)
        guard reading.count > have.count, reading.hasPrefix(have), let wider = widened() else { return selected }
        let more = letters(wider)
        return more.count > have.count && reading.hasPrefix(more) ? wider : selected
    }

    static func markdownTable(_ grid: [[String]]) -> String? {
        let width = grid.map(\.count).max() ?? 0
        guard grid.count >= 2, width >= 2 else { return nil }
        let rows = grid.map { row in
            (row + Array(repeating: "", count: width - row.count)).map { escape($0, kind: .table).replacing("|", with: "\\|") }
        }
        var lines = ["| " + rows[0].joined(separator: " | ") + " |", "|" + Array(repeating: " --- |", count: width).joined()]
        lines += rows.dropFirst().map { "| " + $0.joined(separator: " | ") + " |" }
        return lines.joined(separator: "\n")
    }

    static func blocks(fromOCR observation: DocumentObservation, page: Int) -> [DocumentBlock] {
        let document = observation.document
        let tableRegions = document.tables.map(\.boundingRegion.boundingBox.cgRect)
        let listRegions = document.lists.map(\.boundingRegion.boundingBox.cgRect)
        func inside(_ rect: CGRect, _ regions: [CGRect]) -> Bool {
            regions.contains { $0.insetBy(dx: -0.005, dy: -0.005).contains(CGPoint(x: rect.midX, y: rect.midY)) }
        }
        var placed: [(top: CGFloat, block: DocumentBlock)] = []
        let titleText = document.title?.transcript
        for paragraph in document.paragraphs {
            let rect = paragraph.boundingRegion.boundingBox.cgRect
            guard !inside(rect, tableRegions), !inside(rect, listRegions) else { continue }
            let text = unwrapped(paragraph.transcript)
            guard !text.isEmpty else { continue }
            let kind: DocumentBlock.Kind = text == titleText ? .heading : .paragraph
            placed.append((rect.maxY, DocumentBlock(kind: kind, level: kind == .heading ? 2 : nil, text: escape(text, kind: kind), page: page)))
        }
        for list in document.lists {
            let top = list.boundingRegion.boundingBox.cgRect.maxY
            for (offset, item) in list.items.enumerated() {
                let text = unwrapped(item.itemString)
                let ordered = item.markerString.contains(where: \.isNumber)
                placed.append((top - CGFloat(offset) * 1e-6, DocumentBlock(kind: .listItem, ordered: ordered, text: escape(text, kind: .listItem), page: page)))
            }
        }
        for table in document.tables {
            let grid = table.rows.map { $0.map { $0.content.text.transcript.trimmingCharacters(in: .whitespacesAndNewlines).replacing(/\s+/, with: " ") } }
            if let markdown = markdownTable(grid) {
                placed.append((table.boundingRegion.boundingBox.cgRect.maxY, DocumentBlock(kind: .table, text: markdown, page: page)))
            }
        }
        // Stable sort keeps Vision's paragraph order where tops tie (columns).
        return placed.enumerated().sorted { a, b in
            abs(a.element.top - b.element.top) > 0.002 && !(a.element.block.kind == .paragraph && b.element.block.kind == .paragraph)
                ? a.element.top > b.element.top : a.offset < b.offset
        }.map(\.element.block)
    }

    // MARK: Metadata

    static func metadata(_ document: PDFDocument) -> [String: String] {
        var metadata: [String: String] = [:]
        let keys: [(PDFDocumentAttribute, String)] = [
            (.titleAttribute, "title"), (.authorAttribute, "author"), (.subjectAttribute, "subject"),
            (.creatorAttribute, "creator"), (.producerAttribute, "producer"), (.keywordsAttribute, "keywords"),
        ]
        let attributes = document.documentAttributes ?? [:]
        for (key, name) in keys {
            if let value = attributes[key] as? String, !value.trimmingCharacters(in: .whitespaces).isEmpty {
                metadata[name] = value.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let values = attributes[key] as? [String], !values.isEmpty {
                metadata[name] = values.joined(separator: ", ")
            }
        }
        let formatter = ISO8601DateFormatter()
        if let date = attributes[PDFDocumentAttribute.creationDateAttribute] as? Date { metadata["created"] = formatter.string(from: date) }
        if let date = attributes[PDFDocumentAttribute.modificationDateAttribute] as? Date { metadata["modified"] = formatter.string(from: date) }
        return metadata
    }

    static func outline(_ document: PDFDocument) -> [DocumentOutlineEntry] {
        var entries: [DocumentOutlineEntry] = []
        // The outline comes from the file: a few thousand nested levels overflow a concurrency thread's stack, and
        // shared or unlabeled nodes can make the walk exponential, so depth and visits are both bounded.
        var visits = 0
        func walk(_ node: PDFOutline, level: Int) {
            for index in 0..<node.numberOfChildren {
                visits += 1
                guard visits <= 20_000 else { return }
                guard let child = node.child(at: index) else { continue }
                if let label = child.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                    let page = child.destination?.page.map { document.index(for: $0) + 1 }
                    entries.append(DocumentOutlineEntry(title: label, level: level, page: page))
                }
                if entries.count < 5_000, level < 32 { walk(child, level: level + 1) }
            }
        }
        if let root = document.outlineRoot { walk(root, level: 1) }
        return entries
    }
}
