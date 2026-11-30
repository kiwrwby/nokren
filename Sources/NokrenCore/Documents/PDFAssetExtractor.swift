import CGPDFShim
import CoreGraphics
import Foundation
import PDFKit
import UniformTypeIdentifiers

extension CGRect {
    var area: CGFloat { width * height }
}

struct EmbeddedImage {
    var width: Int
    var height: Int
    var jpegPassthrough: Bool
    var contentHash: String
    var data: Data
}

/// Nothing about an image is described or invented: the pixels are preserved for whatever needs to look at them.
struct PDFAssetExtractor {
    let assetsDirectory: URL

    struct Placement {
        var rect: CGRect
        var file: String
        var page: Int
    }

    private static let minimumPixels = 32 * 32
    /// Slices of a picture cut into strips are reassembled before this test (`tiledGroups`).
    private static let minimumShortSide = 16
    private static let maximumAspect = 20.0
    private static let decorationAreaShare = 0.005
    private static let fullPageAreaShare = 0.95
    /// The file stays in the package; only the per-page references are dropped.
    private static let runningDecorationPageShare = 0.25
    private static let vectorMinimumAreaShare = 0.03
    private static let vectorMaximumAreaShare = 0.85
    private static let maximumVectorRegionsPerPage = 4
    private static let vectorTargetPixels: CGFloat = 1400
    private static let rasterMaximumPixels: CGFloat = 4096

    func extract(url: URL, pageCount: Int, pageAt: (Int) -> PDFPage?,
                 lines: [[PDFExtractor.Line]], tabular: (Int) -> Bool,
                 progress: (Int, Int) -> Void) throws -> (assets: [DocumentAsset], placements: [Int: [Placement]], truncatedPages: [Int]) {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)
        // CGPDF has no unlock API: content streams of an encrypted PDF stay unreadable even with the
        // password (PDFKit decrypted its own copy). The caller turns this into a warning.
        guard let document = CGPDFDocument(url as CFURL), !document.isEncrypted else {
            return ([], [:], [])
        }

        var assetIndexByHash: [String: Int] = [:]
        var allAssets: [DocumentAsset] = []
        var placements: [Int: [Placement]] = [:]
        var truncatedPages: [Int] = []
        for index in 0..<pageCount {
            try Task.checkCancellation()
            progress(index, pageCount)
            autoreleasepool {
                guard let page = document.page(at: index + 1) else { return }
                let scan = PageScanner.scan(page: page)
                if scan.truncated { truncatedPages.append(index + 1) }
                guard !scan.images.isEmpty || !scan.vectorBoxes.isEmpty else { return }
                guard let kitPage = pageAt(index) else { return }
                let geometry = PageGeometry(rotation: Int(page.rotationAngle), mediaBox: page.getBoxRect(.mediaBox))
                let pageBounds = kitPage.bounds(for: .mediaBox)
                var figures: [(rect: CGRect, source: FigureSource)] = []

                // A full-page placement is the scan or the background; leaving it out of the grouping keeps
                // it from joining every figure drawn on top of it.
                let placed = scan.images.map { (rect: geometry.toPageSpace($0.rect), image: $0.image) }.filter { placement in
                    placement.rect.width > 0.5 && placement.rect.height > 0.5
                        && placement.rect.area / max(pageBounds.area, 1) < Self.fullPageAreaShare
                }
                for group in Self.tiledGroups(placed.map(\.rect)) {
                    if group.count == 1, let only = group.first {
                        guard qualifiesAsFigure(placed[only].image, placement: placed[only].rect, pageBounds: pageBounds),
                              !Self.liesUnderProse(placed[only].rect, lines: lines[index]) else { continue }
                        figures.append((placed[only].rect, .raster(placed[only].image)))
                        continue
                    }
                    let region = group.reduce(CGRect.null) { $0.union(placed[$1].rect) }
                    let points = (short: min(region.width, region.height), long: max(region.width, region.height))
                    let share = region.area / max(pageBounds.area, 1)
                    guard share >= Self.decorationAreaShare, share < Self.fullPageAreaShare, points.short >= 8,
                          Double(points.long / points.short) <= Self.maximumAspect,
                          !Self.liesUnderProse(region, lines: lines[index]) else { continue }
                    let signature = group.map { member in
                        "\(placed[member].image.contentHash)@\(Int(placed[member].rect.minX - region.minX)),\(Int(placed[member].rect.minY - region.minY))"
                    }.sorted().joined(separator: "|")
                    let resolution = group.map { member in
                        max(CGFloat(placed[member].image.width) / max(placed[member].rect.width, 1),
                            CGFloat(placed[member].image.height) / max(placed[member].rect.height, 1))
                    }.max() ?? 2
                    figures.append((region, .tiled(hash: DocumentPackage.sha256(Data(signature.utf8)), scale: min(8, max(2, resolution)))))
                }
                if !tabular(index) {
                    if let regions = Self.figureRegions(boxes: scan.vectorBoxes.map(geometry.toPageSpace), page: kitPage, lines: lines[index]) {
                        figures += regions.map { ($0, .vector) }
                    } else if !scan.truncated {
                        truncatedPages.append(index + 1)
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
                    case .tiled(let hash, let scale):
                        if let existing = assetIndexByHash[hash] {
                            if !allAssets[existing].pages.contains(index + 1) { allAssets[existing].pages.append(index + 1) }
                            pagePlacements.append(Placement(rect: figure.rect, file: allAssets[existing].file, page: index + 1))
                            continue
                        }
                        let name = figureName(page: index + 1, figure: named + 1)
                        named += 1
                        guard let asset = write(region: figure.rect, page: kitPage, pageNumber: index + 1, name: name,
                                                scale: Self.capScale(scale, rect: figure.rect), kind: .raster) else { continue }
                        assetIndexByHash[hash] = allAssets.count
                        allAssets.append(asset)
                        pagePlacements.append(Placement(rect: figure.rect, file: asset.file, page: index + 1))
                    case .raster(let image):
                        if let existing = assetIndexByHash[image.contentHash] {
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

        // The page-count test can't tell running decoration from a diagram the document repeats, so the first
        // placement keeps its reference; only the repeats are dropped.
        let decorationThreshold = max(4, Double(pageCount) * Self.runningDecorationPageShare)
        for asset in allAssets where Double(asset.pages.count) > decorationThreshold {
            for page in asset.pages.dropFirst() { placements[page - 1]?.removeAll { $0.file == asset.file } }
        }
        var pruned: [Int: [Placement]] = [:]
        for (page, list) in placements where !list.isEmpty { pruned[page] = list }
        return (allAssets.sorted { $0.file < $1.file }, pruned, truncatedPages)
    }

    private enum FigureSource {
        case raster(EmbeddedImage)
        case tiled(hash: String, scale: CGFloat)
        case vector
    }

    /// A photo on a panel overlaps it, so it stays separate.
    static func tiledGroups(_ rects: [CGRect]) -> [[Int]] {
        var parent = Array(rects.indices)
        func find(_ index: Int) -> Int {
            var root = index
            while parent[root] != root {
                parent[root] = parent[parent[root]]
                root = parent[root]
            }
            return root
        }
        for a in rects.indices {
            for b in (a + 1)..<rects.count {
                let touching = rects[a].insetBy(dx: -1.5, dy: -1.5).intersects(rects[b])
                let overlap = rects[a].intersection(rects[b])
                let covered = overlap.isNull ? 0 : overlap.area / max(min(rects[a].area, rects[b].area), 1)
                if touching && covered < 0.5 { parent[find(a)] = find(b) }
            }
        }
        return Dictionary(grouping: rects.indices, by: find).values.map { $0.sorted() }.sorted { $0[0] < $1[0] }
    }

    private func figureName(page: Int, figure: Int) -> String {
        "page-\(String(format: "%03d", page))-figure-\(String(format: "%02d", figure))"
    }

    private func qualifiesAsFigure(_ image: EmbeddedImage, placement: CGRect, pageBounds: CGRect) -> Bool {
        guard image.width * image.height >= Self.minimumPixels else { return false }
        let short = min(image.width, image.height), long = max(image.width, image.height)
        guard short >= Self.minimumShortSide, Double(long) / Double(short) <= Self.maximumAspect else { return false }
        let share = placement.area / max(pageBounds.area, 1)
        if share >= Self.fullPageAreaShare { return false }
        if share < Self.decorationAreaShare && max(image.width, image.height) < 100 { return false }
        return true
    }

    /// Masks, stencils and exotic colour spaces are applied by the renderer, so the pixels come out as the page
    /// shows them.
    private func write(image: EmbeddedImage, rect: CGRect, page: PDFPage, pageNumber: Int, name: String) -> DocumentAsset? {
        if image.jpegPassthrough {
            let data = image.data
            if let source = CGImageSourceCreateWithData(data as CFData, nil),
               let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                             kCGImageSourceThumbnailMaxPixelSize: 256] as CFDictionary),
               Self.isBlank(preview) { return nil }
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
        guard let rendered = Self.renderRegion(region, of: page, at: scale), !Self.isBlank(rendered),
              let png = Self.encodePNG(rendered) else { return nil }
        do { try png.write(to: assetsDirectory.appending(path: "\(name).png")) } catch { return nil }
        return DocumentAsset(file: "assets/\(name).png", kind: kind, page: pageNumber, pages: [pageNumber],
                             width: rendered.width, height: rendered.height, bytes: png.count, sha256: DocumentPackage.sha256(png))
    }

    private static func capScale(_ scale: CGFloat, rect: CGRect) -> CGFloat {
        let longSide = max(rect.width, rect.height) * scale
        return longSide > rasterMaximumPixels ? scale * rasterMaximumPixels / longSide : scale
    }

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

    /// Judged on a 128×128 reduction with high-quality filtering, where a 1-pixel line on a 1,200-pixel drawing
    /// still reads around 220–228.
    static func isBlank(_ image: CGImage) -> Bool {
        let side = 128
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return false }
        var low = [UInt8](repeating: 255, count: 3), high = [UInt8](repeating: 0, count: 3)
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            for channel in 0..<3 {
                low[channel] = min(low[channel], pixels[offset + channel])
                high[channel] = max(high[channel], pixels[offset + channel])
            }
        }
        let flat = (0..<3).allSatisfy { high[$0] - low[$0] <= 6 }
        return flat || low.allSatisfy { $0 >= 236 }
    }

    static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    static func liesUnderProse(_ region: CGRect, lines: [PDFExtractor.Line]) -> Bool {
        lines.lazy.filter { line in
            line.text.count >= 90 && line.rect.intersection(region).area > line.rect.area * 0.5
        }.prefix(2).count == 2
    }

    /// Bounds the clustering below, which compares overlapping boxes pairwise: about 0.1 s of work.
    private static let maximumBoxComparisons = 50_000_000

    /// nil when the page has too many overlapping boxes to cluster within `maximumComparisons`.
    static func figureRegions(boxes: [CGRect], page: PDFPage, lines: [PDFExtractor.Line],
                              maximumComparisons: Int = maximumBoxComparisons) -> [CGRect]? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.area > 0 else { return [] }
        // A box spanning most of the page is the page border and would merge every figure into one cluster. Thin
        // boxes bridge a diagram's parts but can't qualify a cluster alone.
        let drawable = boxes.filter { box in
            box.width > 0.5 || box.height > 0.5
        }.filter { box in
            !(box.width > bounds.width * 0.7 && box.height > bounds.height * 0.7)
        }
        guard drawable.count >= 2 else { return [] }

        // Strokes of one diagram routinely sit 10–20 pt apart; a tighter gap shreds figures.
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
        // Sweep by minX: only boxes that overlap horizontally can intersect.
        let order = grown.indices.sorted { grown[$0].minX < grown[$1].minX }
        var comparisons = 0
        for (position, a) in order.enumerated() {
            for b in order[(position + 1)...] {
                guard grown[b].minX <= grown[a].maxX else { break }
                comparisons += 1
                if comparisons > maximumComparisons { return nil }
                if grown[a].intersects(grown[b]) { union(a, b) }
            }
        }
        var clusters: [Int: CGRect] = [:]
        var members: [Int: Int] = [:]
        for index in drawable.indices {
            let root = find(index)
            clusters[root] = clusters[root]?.union(drawable[index]) ?? drawable[index]
            members[root, default: 0] += 1
        }
        // A fill and a frame with text on top is a code block or a callout; its text is already in the Markdown.
        let panels = Set(clusters.filter { root, cluster in
            members[root]! <= 3 && lines.contains { cluster.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }
        }.keys)

        // A cluster must contain at least one box with real extent in both dimensions; lines alone
        // (a header rule, a table grid) are layout, not a figure.
        let substantial = Set(drawable.indices.filter { drawable[$0].width >= 3 && drawable[$0].height >= 3 }.map(find))
        return clusters
            .filter { substantial.contains($0.key) && !panels.contains($0.key) }
            .map(\.value)
            .filter { cluster in
                let share = cluster.area / bounds.area
                let short = min(cluster.width, cluster.height), long = max(cluster.width, cluster.height)
                return share >= Self.vectorMinimumAreaShare && share <= Self.vectorMaximumAreaShare
                    && Double(long / max(short, 1)) <= Self.maximumAspect && !liesUnderProse(cluster, lines: lines)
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

/// /Rotate turns the page clockwise: /Rotate 90 maps (x, y) to (y, width − x).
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

enum PageScanner {
    struct Result {
        var images: [(rect: CGRect, image: EmbeddedImage)] = []
        var vectorBoxes: [CGRect] = []
        var truncated = false
    }

    static func scan(page: CGPDFPage) -> Result {
        var scan = NokrenPageScan()
        nokren_scan_pdf_page(page, &scan)
        defer { nokren_scan_free(&scan) }
        var images: [(CGRect, EmbeddedImage)] = []
        // The shim stores a stream drawn again once; its placements share the blob offset.
        var byOffset: [Int: EmbeddedImage] = [:]
        for index in 0..<Int(scan.image_count) {
            let placement = scan.images[index]
            guard let blob = scan.blob else { continue }
            let image = byOffset[placement.data_offset] ?? {
                let data = Data(bytes: blob + Int(placement.data_offset), count: Int(placement.data_length))
                return EmbeddedImage(width: Int(placement.pixel_width), height: Int(placement.pixel_height),
                                     jpegPassthrough: placement.jpeg_passthrough != 0,
                                     contentHash: DocumentPackage.sha256(data), data: data)
            }()
            byOffset[placement.data_offset] = image
            images.append((CGRect(x: placement.x, y: placement.y, width: placement.width, height: placement.height), image))
        }
        var boxes: [CGRect] = []
        for index in 0..<Int(scan.box_count) {
            let box = scan.boxes[index]
            boxes.append(CGRect(x: box.x, y: box.y, width: box.width, height: box.height))
        }
        return Result(images: images, vectorBoxes: boxes, truncated: scan.truncated != 0)
    }
}
