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
    static func textPDF(_ text: NSAttributedString, to url: URL, columns: Int = 1, header: NSAttributedString? = nil, footer: ((Int) -> String)? = nil) {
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
}
