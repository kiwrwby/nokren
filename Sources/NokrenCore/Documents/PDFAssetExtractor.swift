import CGPDFShim
import CoreGraphics
import Foundation
import PDFKit
import UniformTypeIdentifiers

extension CGRect {
    var area: CGFloat { width * height }
}

/// An image XObject as the content stream scan saw it.
struct EmbeddedImage {
    var width: Int
    var height: Int
    /// The stream is JPEG data and no mask, stencil or Decode array would be lost by copying it through.
    var jpegPassthrough: Bool
    var contentHash: String
    var data: Data
}

/// Extracts a PDF's figures into real image files in a scratch folder. Embedded rasters keep their
/// original bytes when possible (a JPEG stream without a mask is copied through untouched); masked,
/// stencil or flate images are rendered from the page at their placement's native resolution, and
/// regions of vector drawing are rasterized at a controlled scale. Nothing about an image is
/// described or invented: the pixels are preserved for whatever needs to look at them.
struct PDFAssetExtractor {
    /// Files land directly here; the package build copies them into `assets/`.
    let assetsDirectory: URL

    /// One figure placement in PDFKit page space (rotation applied), tied to its asset file.
    struct Placement {
        var rect: CGRect
        var file: String
        var page: Int
    }

    // MARK: Thresholds

    /// Smaller images than this are bullets, spacers and inline decorations.
    private static let minimumPixels = 32 * 32
    /// A placement covering less than this share of the page is decoration, unless it is big in pixels.
    private static let decorationAreaShare = 0.005
    /// A placement covering almost the whole page is the page itself: a scan or a background.
    private static let fullPageAreaShare = 0.95
    /// An asset placed on this share of the pages is running decoration (a chapter banner); the file
    /// stays in the package, but the Markdown isn't littered with one reference per page.
    private static let runningDecorationPageShare = 0.25
    private static let vectorMinimumAreaShare = 0.03
    private static let vectorMaximumAreaShare = 0.85
    private static let maximumVectorRegionsPerPage = 4
    /// Vector regions render near this size on the long side, within 2–4× the PDF resolution.
    private static let vectorTargetPixels: CGFloat = 1400
    private static let rasterMaximumPixels: CGFloat = 4096

    // MARK: Entry

    /// - Parameters:
    ///   - pageAt: 0-based page access through the caller's memory-bounded reader.
    ///   - lines: text lines per page (pass 1), used to tell vector figures from panels behind text.
    ///   - tabular: pages the table detector claimed (their grids of rules are not figures).
    /// - Returns: the asset list for the index, and each page's placements in reading order.
    func extract(url: URL, pageCount: Int, pageAt: (Int) -> PDFPage?,
                 lines: [[PDFExtractor.Line]], tabular: (Int) -> Bool,
                 progress: (Int, Int) -> Void) throws -> (assets: [DocumentAsset], placements: [Int: [Placement]]) {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)
        // CGPDF has no unlock API: content streams of an encrypted PDF stay unreadable even with the
        // password (PDFKit decrypted its own copy). The caller turns this into a warning.
        guard let document = CGPDFDocument(url as CFURL), !document.isEncrypted else {
            return ([], [:])
        }

        var assetIndexByHash: [String: Int] = [:]
        var allAssets: [DocumentAsset] = []
        var placements: [Int: [Placement]] = [:]
        for index in 0..<pageCount {
            try Task.checkCancellation()
            progress(index, pageCount)
            autoreleasepool {
                guard let page = document.page(at: index + 1) else { return }
                let scan = PageScanner.scan(page: page)
                guard !scan.images.isEmpty || !scan.vectorBoxes.isEmpty else { return }
                guard let kitPage = pageAt(index) else { return }
                let geometry = PageGeometry(rotation: Int(page.rotationAngle), mediaBox: page.getBoxRect(.mediaBox))
                let pageBounds = kitPage.bounds(for: .mediaBox)
                var figures: [(rect: CGRect, source: FigureSource)] = []

                for (rect, image) in scan.images {
                    let placed = geometry.toPageSpace(rect)
                    guard placed.width > 0.5, placed.height > 0.5,
                          qualifiesAsFigure(image, placement: placed, pageBounds: pageBounds) else { continue }
                    figures.append((placed, .raster(image)))
                }
                if !tabular(index) {
                    for region in Self.figureRegions(boxes: scan.vectorBoxes.map(geometry.toPageSpace), page: kitPage, lines: lines[index]) {
                        figures.append((region, .vector))
                    }
                }

                // Reading order top-to-bottom, left-to-right, matching `PDFExtractor.readingOrder`.
                figures.sort { a, b in
                    let ya = (a.rect.midY / 2).rounded(), yb = (b.rect.midY / 2).rounded()
                    return ya != yb ? ya > yb : a.rect.minX < b.rect.minX
                }
                var named = 0
                var pagePlacements: [Placement] = []
                for figure in figures {
                    switch figure.source {
                    case .raster(let image):
                        if let existing = assetIndexByHash[image.contentHash] {
                            // Same bytes elsewhere in the document: one file, every placement references it.
                            if !allAssets[existing].pages.contains(index + 1) { allAssets[existing].pages.append(index + 1) }
                            pagePlacements.append(Placement(rect: figure.rect, file: allAssets[existing].file, page: index + 1))
                        } else {
                            let name = figureName(page: index + 1, figure: named + 1)
                            named += 1
                            guard let asset = write(image: image, rect: figure.rect, page: kitPage, pageNumber: index + 1, name: name) else { continue }
                            assetIndexByHash[image.contentHash] = allAssets.count
                            allAssets.append(asset)
                            pagePlacements.append(Placement(rect: figure.rect, file: asset.file, page: index + 1))
                        }
                    case .vector:
                        let name = figureName(page: index + 1, figure: named + 1)
                        named += 1
                        guard let asset = write(region: figure.rect, page: kitPage, pageNumber: index + 1, name: name) else { continue }
                        allAssets.append(asset)
                        pagePlacements.append(Placement(rect: figure.rect, file: asset.file, page: index + 1))
                    }
                }
                if !pagePlacements.isEmpty { placements[index] = pagePlacements }
            }
        }

        // Assets placed on a large share of pages are running decoration: keep the file, drop the
        // per-page references so a 300-page manual doesn't carry 300 identical lines.
        let decorationThreshold = max(4, Double(pageCount) * Self.runningDecorationPageShare)
        for asset in allAssets where Double(asset.pages.count) > decorationThreshold {
            for page in asset.pages { placements[page - 1]?.removeAll { $0.file == asset.file } }
        }
        var pruned: [Int: [Placement]] = [:]
        for (page, list) in placements where !list.isEmpty { pruned[page] = list }
        return (allAssets.sorted { $0.file < $1.file }, pruned)
    }

    private enum FigureSource {
        case raster(EmbeddedImage)
        case vector
    }

    private func figureName(page: Int, figure: Int) -> String {
        "page-\(String(format: "%03d", page))-figure-\(String(format: "%02d", figure))"
    }

    /// What survives as a figure: real pixels (not a bullet), a real area of the page (not an icon,
    /// not the page itself — a full-page placement is the scan or the background, and the page's own
    /// text or OCR covers it).
    private func qualifiesAsFigure(_ image: EmbeddedImage, placement: CGRect, pageBounds: CGRect) -> Bool {
        guard image.width * image.height >= Self.minimumPixels else { return false }
        let share = placement.area / max(pageBounds.area, 1)
        if share >= Self.fullPageAreaShare { return false }
        if share < Self.decorationAreaShare && max(image.width, image.height) < 100 { return false }
        return true
    }

    // MARK: Writing

    /// An embedded image becomes a file: the original JPEG bytes when nothing would be lost, a
    /// native-resolution render of its placement otherwise (masks, stencils and exotic colour spaces
    /// are applied by the renderer, so the pixels come out as the page shows them).
    private func write(image: EmbeddedImage, rect: CGRect, page: PDFPage, pageNumber: Int, name: String) -> DocumentAsset? {
        if image.jpegPassthrough {
            let data = image.data
            do { try data.write(to: assetsDirectory.appending(path: "\(name).jpg")) } catch { return nil }
            return DocumentAsset(file: "assets/\(name).jpg", kind: .raster, page: pageNumber, pages: [pageNumber],
                                 width: image.width, height: image.height, bytes: data.count, sha256: image.contentHash)
        }
        let scale = min(8, max(CGFloat(image.width) / max(rect.width, 1), CGFloat(image.height) / max(rect.height, 1)))
        return write(region: rect, page: page, pageNumber: pageNumber, name: name, scale: Self.capScale(scale, rect: rect), kind: .raster)
    }

    private func write(region: CGRect, page: PDFPage, pageNumber: Int, name: String) -> DocumentAsset? {
        let scale = Self.capScale(min(max(2, Self.vectorTargetPixels / max(region.width, region.height, 1)), 4), rect: region)
        return write(region: region, page: page, pageNumber: pageNumber, name: name, scale: scale, kind: .vector)
    }

    private func write(region: CGRect, page: PDFPage, pageNumber: Int, name: String, scale: CGFloat, kind: DocumentAsset.Kind) -> DocumentAsset? {
        guard let rendered = Self.renderRegion(region, of: page, at: scale),
              let png = Self.encodePNG(rendered) else { return nil }
        do { try png.write(to: assetsDirectory.appending(path: "\(name).png")) } catch { return nil }
        return DocumentAsset(file: "assets/\(name).png", kind: kind, page: pageNumber, pages: [pageNumber],
                             width: rendered.width, height: rendered.height, bytes: png.count, sha256: DocumentPackage.sha256(png))
    }

    private static func capScale(_ scale: CGFloat, rect: CGRect) -> CGFloat {
        let longSide = max(rect.width, rect.height) * scale
        return longSide > rasterMaximumPixels ? scale * rasterMaximumPixels / longSide : scale
    }

    /// Renders `rect` (PDFKit page space) at `scale` pixels per point, on white, like the page prints.
    static func renderRegion(_ rect: CGRect, of page: PDFPage, at scale: CGFloat) -> CGImage? {
        let width = max(1, Int((rect.width * scale).rounded())), height = max(1, Int((rect.height * scale).rounded()))
        guard width <= 8192, height <= 8192,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        page.draw(with: .mediaBox, to: context)
        return context.makeImage()
    }

    static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    // MARK: Vector figure regions

    /// Clusters the page's vector drawing bounds into figure regions: connected boxes that together
    /// cover a meaningful part of the page, without paragraph text inside (that's a panel behind
    /// text) and without being the page frame. Tabular pages are excluded by the caller.
    static func figureRegions(boxes: [CGRect], page: PDFPage, lines: [PDFExtractor.Line]) -> [CGRect] {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.area > 0 else { return [] }
        // A box spanning most of the page in both dimensions is the page border; it would merge every
        // real figure into one oversized cluster. Thin boxes (axis lines, rules) take part in
        // clustering — they bridge a diagram's parts — but can't qualify a cluster on their own.
        let drawable = boxes.filter { box in
            box.width > 0.5 || box.height > 0.5
        }.filter { box in
            !(box.width > bounds.width * 0.7 && box.height > bounds.height * 0.7)
        }
        guard drawable.count >= 2 else { return [] }

        // Union-find over boxes that touch once grown by a small gap: separate strokes of one
        // diagram routinely sit 10–20 pt apart, so a tighter gap shreds figures apart.
        let grown = drawable.map { $0.insetBy(dx: -12, dy: -12) }
        var parent = Array(grown.indices)
        func find(_ index: Int) -> Int {
            var root = index
            while parent[root] != root { root = parent[root] }
            var current = index
            while parent[current] != root { (parent[current], current) = (root, parent[current]) }
            return root
        }
        func union(_ a: Int, _ b: Int) { parent[find(a)] = find(b) }
        for a in grown.indices {
            for b in (a + 1)..<grown.count where grown[a].intersects(grown[b]) { union(a, b) }
        }
        var clusters: [Int: CGRect] = [:]
        for index in drawable.indices {
            let root = find(index)
            clusters[root] = clusters[root]?.union(drawable[index]) ?? drawable[index]
        }

        // A cluster must contain at least one box with real extent in both dimensions; lines alone
        // (a header rule, a table grid) are layout, not a figure.
        let substantial = Set(drawable.indices.filter { drawable[$0].width >= 3 && drawable[$0].height >= 3 }.map(find))
        return clusters
            .filter { substantial.contains($0.key) }
            .map(\.value)
            .filter { cluster in
                let share = cluster.area / bounds.area
                guard share >= Self.vectorMinimumAreaShare, share <= Self.vectorMaximumAreaShare else { return false }
                // Two or more paragraph-length lines mostly inside the cluster: coloured panel or
                // sidebar behind prose. Short label text inside a diagram doesn't count.
                let prose = lines.filter { line in
                    line.text.count >= 90 && line.rect.intersection(cluster).area > line.rect.area * 0.5
                }
                return prose.count < 2
            }
            .sorted { $0.area > $1.area }
            .prefix(Self.maximumVectorRegionsPerPage)
            .sorted { a, b in
                let ya = (a.midY / 2).rounded(), yb = (b.midY / 2).rounded()
                return ya != yb ? ya > yb : a.minX < b.minX
            }
    }
}

// MARK: - Page geometry

/// Maps unrotated user space (where the content stream lives) to PDFKit's page space (where
/// selections, bounds and renders live), applying the page's /Rotate. Rotation shows the page turned
/// clockwise, so the unrotated corners move as: /Rotate 90 → (x, y) becomes (y, width − x).
struct PageGeometry {
    let rotation: Int
    let mediaBox: CGRect

    func toPageSpace(_ rect: CGRect) -> CGRect {
        let corners = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
        ].map(map)
        guard let minimumX = corners.map(\.x).min(), let maximumX = corners.map(\.x).max(),
              let minimumY = corners.map(\.y).min(), let maximumY = corners.map(\.y).max() else { return rect }
        return CGRect(x: minimumX, y: minimumY, width: maximumX - minimumX, height: maximumY - minimumY)
    }

    private func map(_ point: CGPoint) -> CGPoint {
        let u = point.x - mediaBox.minX, v = point.y - mediaBox.minY
        switch ((rotation % 360) + 360) % 360 {
        case 90: return CGPoint(x: v, y: mediaBox.width - u)
        case 180: return CGPoint(x: mediaBox.width - u, y: mediaBox.height - v)
        case 270: return CGPoint(x: mediaBox.height - v, y: u)
        default: return CGPoint(x: u, y: v)
        }
    }
}

// MARK: - Content stream scan

/// One page's image draws and vector drawing bounds. The C shim walks the content stream and tracks
/// the graphics state (q/Q/cm), so placements come out in page coordinates.
enum PageScanner {
    struct Result {
        /// Image placements: the unit square under the CTM at the `Do`, in unrotated user space.
        var images: [(rect: CGRect, image: EmbeddedImage)] = []
        /// Bounding boxes of painted paths and shadings, in unrotated user space.
        var vectorBoxes: [CGRect] = []
    }

    static func scan(page: CGPDFPage) -> Result {
        var scan = NokrenPageScan()
        nokren_scan_pdf_page(page, &scan)
        defer { nokren_scan_free(&scan) }
        var images: [(CGRect, EmbeddedImage)] = []
        for index in 0..<Int(scan.image_count) {
            let placement = scan.images[index]
            guard let blob = scan.blob else { continue }
            let data = Data(bytes: blob + Int(placement.data_offset), count: Int(placement.data_length))
            let image = EmbeddedImage(width: Int(placement.pixel_width), height: Int(placement.pixel_height),
                                      jpegPassthrough: placement.jpeg_passthrough != 0,
                                      contentHash: DocumentPackage.sha256(data), data: data)
            images.append((CGRect(x: placement.x, y: placement.y, width: placement.width, height: placement.height), image))
        }
        var boxes: [CGRect] = []
        for index in 0..<Int(scan.box_count) {
            let box = scan.boxes[index]
            boxes.append(CGRect(x: box.x, y: box.y, width: box.width, height: box.height))
        }
        return Result(images: images, vectorBoxes: boxes)
    }
}
