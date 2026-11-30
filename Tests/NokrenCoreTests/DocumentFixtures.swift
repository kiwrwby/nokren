import AppKit
import PDFKit

/// Real PDFs built at test time with the AppKit text system: searchable text with genuine layout,
/// two-column flow, tables, links, a scanned (image-only) page, encryption. Nothing is downloaded.
enum DocumentFixtures {
    static let pageSize = CGSize(width: 612, height: 792)
    static let margin: CGFloat = 54

    static func body(_ text: String, size: CGFloat = 11) -> NSAttributedString {
        NSAttributedString(string: text + "\n", attributes: [.font: NSFont(name: "Helvetica", size: size)!])
    }

    static func heading(_ text: String, size: CGFloat = 20) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = 10
        style.paragraphSpacing = 4
        return NSAttributedString(string: text + "\n", attributes: [.font: NSFont(name: "Helvetica-Bold", size: size)!, .paragraphStyle: style])
    }

    static func paragraph(_ text: String, size: CGFloat = 11) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 8
        return NSAttributedString(string: text + "\n", attributes: [.font: NSFont(name: "Helvetica", size: size)!, .paragraphStyle: style])
    }

    /// Lays `text` out in `columns` per page (with an optional full-width header on page 1) and writes a text PDF.
    /// `decorate` draws extra content on each page in unflipped page coordinates (stamps, larger footers).
    static func textPDF(_ text: NSAttributedString, to url: URL, columns: Int = 1, header: NSAttributedString? = nil, footer: ((Int) -> String)? = nil,
                        decorate: ((Int) -> Void)? = nil) {
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let gap: CGFloat = 24
        let width = (pageSize.width - 2 * margin - CGFloat(columns - 1) * gap) / CGFloat(columns)
        let fullHeight = pageSize.height - 2 * margin

        var headerHeight: CGFloat = 0
        var headerLayout: NSLayoutManager?
        if let header {
            let headerStorage = NSTextStorage(attributedString: header)
            let manager = NSLayoutManager()
            headerStorage.addLayoutManager(manager)
            let container = NSTextContainer(size: CGSize(width: pageSize.width - 2 * margin, height: fullHeight))
            manager.addTextContainer(container)
            manager.ensureLayout(for: container)
            headerHeight = manager.usedRect(for: container).height + 18
            headerLayout = manager
            objc_setAssociatedObject(manager, "storage", headerStorage, .OBJC_ASSOCIATION_RETAIN)
        }

        var containers: [NSTextContainer] = []
        repeat {
            let firstPage = containers.count < columns
            let container = NSTextContainer(size: CGSize(width: width, height: fullHeight - (firstPage ? headerHeight : 0)))
            layout.addTextContainer(container)
            containers.append(container)
            layout.ensureLayout(for: container)
        } while NSMaxRange(layout.glyphRange(for: containers.last!)) < layout.numberOfGlyphs && containers.count < 400

        var box = CGRect(origin: .zero, size: pageSize)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        var page = 0
        for start in stride(from: 0, to: containers.count, by: columns) {
            page += 1
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            context.translateBy(x: 0, y: pageSize.height)
            context.scaleBy(x: 1, y: -1)
            var top = margin
            if page == 1, let headerLayout, let container = headerLayout.textContainers.first {
                headerLayout.drawGlyphs(forGlyphRange: headerLayout.glyphRange(for: container), at: CGPoint(x: margin, y: margin))
                top += headerHeight
            }
            for column in 0..<columns where start + column < containers.count {
                let range = layout.glyphRange(for: containers[start + column])
                let origin = CGPoint(x: margin + CGFloat(column) * (width + gap), y: top)
                layout.drawBackground(forGlyphRange: range, at: origin)
                layout.drawGlyphs(forGlyphRange: range, at: origin)
            }
            if let footer {
                NSAttributedString(string: footer(page), attributes: [.font: NSFont(name: "Helvetica", size: 8)!])
                    .draw(at: CGPoint(x: margin, y: pageSize.height - margin / 2))
            }
            NSGraphicsContext.restoreGraphicsState()
            if let decorate {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                decorate(page)
                NSGraphicsContext.restoreGraphicsState()
            }
            context.endPDFPage()
        }
        context.closePDF()
    }

    /// Adds a URI link annotation over the first occurrence of `anchor`.
    static func addLink(to url: URL, anchor: String, target: String) {
        let document = PDFDocument(url: url)!
        guard let selection = document.findString(anchor, withOptions: []).first, let page = selection.pages.first else { return }
        let annotation = PDFAnnotation(bounds: selection.bounds(for: page), forType: .link, withProperties: nil)
        annotation.url = URL(string: target)
        page.addAnnotation(annotation)
        document.write(to: url)
    }

    /// An image-only page per string: rendered at 200 dpi, rotated slightly, with light noise. No text layer.
    static func scannedPDF(_ pages: [NSAttributedString], to url: URL) {
        var box = CGRect(origin: .zero, size: pageSize)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        for text in pages {
            let scale: CGFloat = 200 / 72
            let width = Int(pageSize.width * scale), height = Int(pageSize.height * scale)
            let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            bitmap.setFillColor(gray: 0.97, alpha: 1)
            bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
            var generator = SystemRandomNumberGenerator()
            for _ in 0..<4000 {
                bitmap.setFillColor(gray: CGFloat.random(in: 0.6...0.9, using: &generator), alpha: 1)
                bitmap.fill(CGRect(x: Int.random(in: 0..<width, using: &generator), y: Int.random(in: 0..<height, using: &generator), width: 2, height: 2))
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
            bitmap.translateBy(x: 0, y: CGFloat(height))
            bitmap.scaleBy(x: scale, y: -scale)
            bitmap.rotate(by: 0.006)
            text.draw(in: CGRect(x: margin, y: margin, width: pageSize.width - 2 * margin, height: pageSize.height - 2 * margin))
            NSGraphicsContext.restoreGraphicsState()
            context.beginPDFPage(nil)
            context.draw(bitmap.makeImage()!, in: box)
            context.endPDFPage()
        }
        context.closePDF()
    }

    static func table(_ rows: [[String]]) -> NSAttributedString {
        let table = NSTextTable()
        table.numberOfColumns = rows.map(\.count).max() ?? 1
        table.setContentWidth(100, type: .percentageValueType)
        let result = NSMutableAttributedString()
        for (r, row) in rows.enumerated() {
            for (c, cell) in row.enumerated() {
                let block = NSTextTableBlock(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                block.setWidth(1, type: .absoluteValueType, for: .border)
                block.setBorderColor(.black)
                block.setWidth(4, type: .absoluteValueType, for: .padding)
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                let font = r == 0 ? NSFont(name: "Helvetica-Bold", size: 10)! : NSFont(name: "Helvetica", size: 10)!
                result.append(NSAttributedString(string: cell + "\n", attributes: [.font: font, .paragraphStyle: style]))
            }
        }
        return result
    }

    static func lorem(_ words: Int, seed: Int) -> String {
        let vocabulary = ["signal", "layer", "model", "result", "method", "sample", "measure", "system", "value", "process",
                          "network", "error", "data", "field", "range", "test", "frame", "noise", "graph", "order"]
        return (0..<words).map { vocabulary[($0 * 7 + seed * 3) % vocabulary.count] }.joined(separator: " ")
    }

    // MARK: Raw PDFs

    /// An image XObject exactly as the test wants it on the page: chosen bytes, chosen filter, no
    /// producer quirks between the test and the content stream.
    struct RawImage {
        var name: String
        var width: Int
        var height: Int
        /// "/DCTDecode" with JPEG bytes, or no filter with plain RGB bytes.
        var filter: String?
        var data: Data

        /// A real JPEG with a gradient, so the bytes aren't a uniform grey.
        static func jpeg(_ name: String, width: Int, height: Int) -> RawImage {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                       bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            for y in 0..<height {
                for x in 0..<width {
                    rep.setColor(NSColor(calibratedRed: CGFloat(x) / CGFloat(max(width - 1, 1)),
                                         green: CGFloat(y) / CGFloat(max(height - 1, 1)),
                                         blue: CGFloat((x + y) % 7) / 7, alpha: 1), atX: x, y: y)
                }
            }
            return RawImage(name: name, width: width, height: height, filter: "/DCTDecode",
                            data: rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])!)
        }

        /// Uncompressed DeviceRGB bytes: no filter, so the extractor can't pass the stream through
        /// and has to render the placement.
        static func rgb(_ name: String, width: Int, height: Int) -> RawImage {
            var bytes = [UInt8]()
            bytes.reserveCapacity(width * height * 3)
            for y in 0..<height {
                for x in 0..<width {
                    bytes += [UInt8(x * 255 / max(width - 1, 1)), UInt8(y * 255 / max(height - 1, 1)), 128]
                }
            }
            return RawImage(name: name, width: width, height: height, filter: nil, data: Data(bytes))
        }
    }

    /// Writes a minimal single-file PDF by hand: catalog, pages, one content stream each, shared
    /// image XObjects referenced by name. `/Rotate` is honoured, text uses a standard font. `forms`
    /// are Form XObjects (name, content stream) that can draw every image and form, themselves included.
    /// `outline` adds top-level bookmarks to 1-based pages (PDFKit doesn't write the outlines it is given).
    static func rawPDF(pages: [(content: String, rotate: Int)], images: [RawImage], forms: [(name: String, content: String)] = [],
                       outline: [(title: String, page: Int)] = [], to url: URL) {
        var offsets: [Int] = []
        var body = Data("%PDF-1.7\n".utf8)

        func object(_ number: Int, _ text: String) {
            offsets.append(body.count)
            body.append(Data("\(number) 0 obj\n\(text)\nendobj\n".utf8))
        }

        func streamObject(_ number: Int, dictionary: String, payload: Data) {
            offsets.append(body.count)
            body.append(Data("\(number) 0 obj\n<< \(dictionary) /Length \(payload.count) >>\nstream\n".utf8))
            body.append(payload)
            body.append(Data("\nendstream\nendobj\n".utf8))
        }

        let pageNumbers = (0..<pages.count).map { 3 + $0 * 2 }
        let kids = pageNumbers.map { "\($0) 0 R" }.joined(separator: " ")
        let fontNumber = 3 + pages.count * 2 + images.count + forms.count
        let outlineNumber = fontNumber + 1
        object(1, outline.isEmpty ? "<< /Type /Catalog /Pages 2 0 R >>" : "<< /Type /Catalog /Pages 2 0 R /Outlines \(outlineNumber) 0 R >>")
        object(2, "<< /Type /Pages /Kids [\(kids)] /Count \(pages.count) >>")
        let names = images.map(\.name) + forms.map(\.name)
        let xobjects = names.isEmpty ? "" : "/XObject << \(names.enumerated().map { "/\($0.element) \(3 + pages.count * 2 + $0.offset) 0 R" }.joined(separator: " ")) >>"
        for (index, page) in pages.enumerated() {
            let rotate = page.rotate == 0 ? "" : "/Rotate \(page.rotate)"
            object(3 + index * 2, """
                << /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] \(rotate) /Resources << /Font << /F1 \(fontNumber) 0 R >> \(xobjects) >> /Contents \(4 + index * 2) 0 R >>
                """)
            streamObject(4 + index * 2, dictionary: "", payload: Data(page.content.utf8))
        }
        // Image XObjects come after the pages' objects; the font dictionary closes the file.
        for (index, image) in images.enumerated() {
            let filter = image.filter.map { "/Filter \($0)" } ?? ""
            streamObject(3 + pages.count * 2 + index,
                         dictionary: "/Type /XObject /Subtype /Image /Width \(image.width) /Height \(image.height) /ColorSpace /DeviceRGB /BitsPerComponent 8 \(filter)",
                         payload: image.data)
        }
        for (index, form) in forms.enumerated() {
            streamObject(3 + pages.count * 2 + images.count + index,
                         dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 612 792] /Resources << /Font << /F1 \(fontNumber) 0 R >> \(xobjects) >>",
                         payload: Data(form.content.utf8))
        }
        object(fontNumber, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        if !outline.isEmpty {
            object(outlineNumber, "<< /Type /Outlines /First \(outlineNumber + 1) 0 R /Last \(outlineNumber + outline.count) 0 R /Count \(outline.count) >>")
            for (index, entry) in outline.enumerated() {
                let number = outlineNumber + 1 + index
                let siblings = (index > 0 ? "/Prev \(number - 1) 0 R " : "") + (index + 1 < outline.count ? "/Next \(number + 1) 0 R" : "")
                object(number, "<< /Title (\(entry.title)) /Parent \(outlineNumber) 0 R \(siblings) /Dest [\(pageNumbers[entry.page - 1]) 0 R /XYZ 0 792 0] >>")
            }
        }

        let xrefOffset = body.count
        let count = 3 + pages.count * 2 + images.count + forms.count + (outline.isEmpty ? 0 : outline.count + 1)
        body.append(Data("xref\n0 \(count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets {
            body.append(Data(String(format: "%010d 00000 n \n", offset).utf8))
        }
        body.append(Data("trailer << /Size \(count + 1) /Root 1 0 R >>\nstartxref\n\(xrefOffset)\n%%EOF\n".utf8))
        try! body.write(to: url)
    }

    /// Content stream that draws a name at a position: `BT /F1 12 Tf x y Td (text) Tj ET`.
    static func rawText(_ text: String, x: Int, y: Int, size: Int = 12) -> String {
        "BT /F1 \(size) Tf \(x) \(y) Td (\(text)) Tj ET"
    }

    /// Content stream that draws an image into `x y w h` (PDF user space).
    static func rawImageDraw(_ name: String, x: Int, y: Int, width: Int, height: Int) -> String {
        "q \(width) 0 0 \(height) \(x) \(y) cm /\(name) Do Q"
    }
}
