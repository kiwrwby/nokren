import Foundation

/// Reads one part of a converted package: a chunk, a section (heading to the next heading of the same
/// or a higher level) or a page range. Every result starts with the page marker it begins on, so a
/// reader can cite pages without seeing the rest of the document.
public struct DocumentReader: Sendable {
    public enum Selection: Sendable {
        case chunk(String)
        case section(String)
        case pages(ClosedRange<Int>)

        public var label: String {
            switch self {
            case .chunk(let id): "chunk \(id)"
            case .section(let id): "section \(id)"
            case .pages(let range): "pages \(range.lowerBound)–\(range.upperBound)"
            }
        }
    }

    public struct Read: Codable, Sendable, Equatable {
        public var source: String
        public var selection: String
        public var title: String?
        /// First and last source page of the returned text.
        public var pages: [Int]
        public var tokens: Int
        public var markdown: String
    }

    public var package: URL
    public var index: DocumentPackage.Index

    public init(package: URL, index: DocumentPackage.Index) {
        self.package = package
        self.index = index
    }

    public func read(_ selection: Selection) -> Read? {
        switch selection {
        case .chunk(let id):
            guard let chunk = index.chunks.first(where: { $0.id == id }), chunk.file.wholeMatch(of: /chunks\/c\d{4,}\.md/) != nil,
                  let text = try? String(contentsOf: package.appending(path: chunk.file), encoding: .utf8) else { return nil }
            return result(selection, title: chunk.title, pages: chunk.pages, text: text)

        case .pages(let range):
            guard range.lowerBound <= index.source.pages, let document = documentLines() else { return nil }
            let last = min(range.upperBound, index.source.pages)
            guard let start = document.firstIndex(of: marker(range.lowerBound)) else { return nil }
            let end = document[start...].firstIndex(of: marker(last + 1)) ?? document.endIndex
            return result(selection, title: nil, pages: [range.lowerBound, last], text: document[start..<end].joined(separator: "\n"))

        case .section(let id):
            guard let section = index.sections.first(where: { $0.id == id }), let document = documentLines() else { return nil }
            let heading = String(repeating: "#", count: section.level) + " " + section.title
            let matches = document.indices.filter { document[$0] == heading }
            guard section.occurrence >= 1, section.occurrence <= matches.count else { return nil }
            let start = matches[section.occurrence - 1]
            var end = document.endIndex
            var lastPage = section.page
            for line in document[(start + 1)...] {
                if let page = pageNumber(line) {
                    lastPage = page
                } else if let level = headingLevel(line), level <= section.level {
                    end = document[(start + 1)...].firstIndex(of: line)!
                    break
                }
            }
            // A heading that ends the section may sit right after a page marker that belongs to the next part.
            var body = Array(document[start..<end])
            while let last = body.last, last.isEmpty || pageNumber(last) != nil {
                if let page = pageNumber(last), page == lastPage { lastPage = max(section.page, page - 1) }
                body.removeLast()
            }
            return result(selection, title: section.title, pages: [section.page, lastPage], text: marker(section.page) + "\n\n" + body.joined(separator: "\n"))
        }
    }

    private func result(_ selection: Selection, title: String?, pages: [Int], text: String) -> Read {
        let markdown = text.trimmingCharacters(in: .newlines) + "\n"
        return Read(source: index.source.name, selection: selection.label, title: title, pages: pages,
                    tokens: TokenEstimate.count(markdown), markdown: markdown)
    }

    private func documentLines() -> [String]? {
        (try? String(contentsOf: package.appending(path: "document.md"), encoding: .utf8))?.components(separatedBy: "\n")
    }

    private func marker(_ page: Int) -> String { "<!-- page \(page) -->" }

    private func pageNumber(_ line: String) -> Int? {
        guard let match = line.wholeMatch(of: /<!-- page (\d+) -->/) else { return nil }
        return Int(match.1)
    }

    private func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        return (1...6).contains(hashes) && line.dropFirst(hashes).first == " " ? hashes : nil
    }
}
