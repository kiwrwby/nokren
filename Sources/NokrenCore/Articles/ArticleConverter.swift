import Foundation
import libxml2
import NokrenBridge

/// A web page saved from the browser, to become one Markdown file.
public struct ArticleConversionRequest: Codable, Sendable, Hashable {
    /// The page's HTML as the browser rendered it, staged by the bridge. Removed after a successful run.
    public var source: URL
    public var pageURL: URL
    public var title: String
    public var destinationDirectory: URL

    public init(source: URL, pageURL: URL, title: String, destinationDirectory: URL) {
        self.source = source
        self.pageURL = pageURL
        self.title = title
        self.destinationDirectory = destinationDirectory
    }
}

public enum ArticleError: LocalizedError, Equatable {
    case unreadable
    case noArticle
    case destinationUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable: "The page's HTML couldn't be read."
        case .noArticle: "No readable article was found on this page."
        case .destinationUnavailable(let path): "Couldn't write to \(path)."
        }
    }
}

/// HTML → Markdown for articles: picks the main content (Readability-style: `<article>`, `<main>`, or
/// the element holding the most paragraph text), drops navigation, ads and scripts, and writes the
/// rest as Markdown. Runs on the HTML the browser captured; nothing is fetched, images stay links.
public struct ArticleConverter: Sendable {
    public init() {}

    public func run(_ request: ArticleConversionRequest, progress: @escaping @Sendable (JobProgress) -> Void) async throws -> JobOutcome {
        progress(JobProgress(phase: "Reading Article"))
        guard let html = try? Data(contentsOf: request.source) else { throw ArticleError.unreadable }
        try Task.checkCancellation()
        let article = try Self.markdown(html: html, pageURL: request.pageURL, title: request.title)
        try Task.checkCancellation()
        progress(JobProgress(fraction: 0.9, phase: "Saving"))
        let output: URL
        do {
            try FileManager.default.createDirectory(at: request.destinationDirectory, withIntermediateDirectories: true)
            let temporary = OutputFile.temporaryURL(in: request.destinationDirectory, fileExtension: "md")
            try Data(article.markdown.utf8).write(to: temporary)
            do {
                output = try OutputFile.commit(temporary, directory: request.destinationDirectory, baseName: Self.fileName(article.title, url: request.pageURL), fileExtension: "md")
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                throw error
            }
        } catch {
            throw ArticleError.destinationUnavailable(request.destinationDirectory.path)
        }
        try? FileManager.default.removeItem(at: request.source)
        return JobOutcome(outputs: [output], inputBytes: Int64(html.count), outputBytes: OutputFile.size(of: output),
                          notes: ["About \(article.words.formatted()) words."])
    }

    public struct Article: Equatable {
        public var title: String
        public var markdown: String
        public var words: Int
    }

    public static func markdown(html: Data, pageURL: URL, title preferred: String) throws -> Article {
        guard let document = Self.parse(html), let root = document.rootElement() else { throw ArticleError.unreadable }
        let base = (try? root.nodes(forXPath: "//head/base/@href").first?.stringValue).flatMap { URL(string: $0, relativeTo: pageURL) } ?? pageURL
        guard let content = Self.mainContent(root) else { throw ArticleError.noArticle }
        Self.clean(content)
        // The article's own heading beats the tab title ("Tide" over "Tide - Wikipedia").
        let heading = ((try? content.nodes(forXPath: ".//h1").first?.stringValue) ?? nil)?
            .replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
        let title = Self.title(preferred: heading.flatMap { $0.isEmpty ? nil : $0 } ?? preferred, root: root)
        var writer = MarkdownWriter(base: base)
        writer.blocks(of: content)
        var body = writer.output.trimmingCharacters(in: .whitespacesAndNewlines)
        // The title usually opens the article too.
        let titleLine = "# " + MarkdownWriter.escape(title)
        if body.hasPrefix(titleLine + "\n") || body == titleLine { body = String(body.dropFirst(titleLine.count)).trimmingCharacters(in: .whitespacesAndNewlines) }
        let words = body.split(whereSeparator: \.isWhitespace).count
        guard words >= 40 else { throw ArticleError.noArticle }
        let markdown = "\(titleLine)\n\n<\(pageURL.absoluteString)>\n\n\(body)\n"
        return Article(title: title, markdown: markdown, words: words)
    }

    /// HTML5 → XMLDocument. Foundation's `.documentTidyHTML` knows only HTML 4 and drops `article`,
    /// `nav`, `aside`, `figure`…, which is exactly the structure content selection needs. libxml2's
    /// HTML parser keeps them; its XML serialization then loads as a plain XMLDocument. No network
    /// (`HTML_PARSE_NONET`), and the DOCTYPE (an external DTD reference) is dropped.
    static func parse(_ html: Data) -> XMLDocument? {
        let options = Int32(HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue | HTML_PARSE_RECOVER.rawValue)
        let parsed = html.withUnsafeBytes { bytes -> htmlDocPtr? in
            guard let base = bytes.baseAddress, bytes.count <= Int(Int32.max) else { return nil }
            return htmlReadMemory(base.assumingMemoryBound(to: CChar.self), Int32(bytes.count), nil, "UTF-8", options)
        }
        guard let parsed else { return nil }
        defer { xmlFreeDoc(parsed) }
        if let dtd = xmlGetIntSubset(parsed) {
            xmlUnlinkNode(UnsafeMutablePointer(OpaquePointer(dtd)))
            xmlFreeDtd(dtd)
        }
        guard let buffer = xmlBufferCreate() else { return nil }
        defer { xmlBufferFree(buffer) }
        guard let context = xmlSaveToBuffer(buffer, "UTF-8", Int32(XML_SAVE_AS_XML.rawValue | XML_SAVE_NO_DECL.rawValue)) else { return nil }
        xmlSaveDoc(context, parsed)
        xmlSaveClose(context)
        guard let content = xmlBufferContent(buffer) else { return nil }
        let xml = Data(bytes: content, count: Int(xmlBufferLength(buffer)))
        return try? XMLDocument(data: xml, options: [.nodeLoadExternalEntitiesNever])
    }

    // MARK: Content selection

    static func title(preferred: String, root: XMLElement) -> String {
        let candidates = [preferred,
                          (try? root.nodes(forXPath: "//meta[@property='og:title']/@content").first?.stringValue) ?? nil,
                          (try? root.nodes(forXPath: "//title").first?.stringValue) ?? nil]
        let title = candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? "Article"
        return String(title.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(300))
    }

    static func mainContent(_ root: XMLElement) -> XMLElement? {
        func elements(_ xpath: String) -> [XMLElement] { ((try? root.nodes(forXPath: xpath)) ?? []).compactMap { $0 as? XMLElement } }
        func textLength(_ element: XMLElement) -> Int { paragraphText(element) }
        // Explicit markup first: the largest <article>, an articleBody, then <main>.
        for xpath in ["//article", "//*[@itemprop='articleBody']", "//main", "//*[@role='main']"] {
            if let best = elements(xpath).max(by: { textLength($0) < textLength($1) }), textLength(best) >= 400 { return best }
        }
        // Otherwise the parent that collects the most paragraph text, with a share for the grandparent.
        var scores: [ObjectIdentifier: (element: XMLElement, score: Double)] = [:]
        for paragraph in elements("//p | //pre | //blockquote") {
            let text = paragraph.stringValue ?? ""
            guard text.count >= 25, let parent = paragraph.parent as? XMLElement else { continue }
            let score = 1 + Double(text.filter { $0 == "," || $0 == "，" }.count) + min(Double(text.count) / 100, 3)
            scores[ObjectIdentifier(parent), default: (parent, 0)].score += score
            if let grandparent = parent.parent as? XMLElement {
                scores[ObjectIdentifier(grandparent), default: (grandparent, 0)].score += score / 2
            }
        }
        return scores.values.max { $0.score < $1.score }?.element
    }

    /// Characters inside paragraph-like elements; navigation lists and link farms barely count.
    static func paragraphText(_ element: XMLElement) -> Int {
        ((try? element.nodes(forXPath: ".//p | .//pre | .//blockquote | .//li")) ?? []).reduce(0) { $0 + ($1.stringValue?.count ?? 0) }
    }

    static let dropped: Set<String> = [
        "script", "style", "noscript", "template", "svg", "canvas", "iframe", "object", "embed", "form", "button",
        "input", "select", "textarea", "nav", "aside", "footer", "dialog", "link", "meta", "head",
    ]
    static let droppedRoles: Set<String> = ["navigation", "banner", "contentinfo", "complementary", "dialog", "alert", "search", "menu", "toolbar"]
    static var unlikely: Regex<Substring> { /(?i)comment|share|social|related|promo|advert|\bads?\b|sponsor|sidebar|cookie|consent|newsletter|subscribe|signup|footer|\bnav|menu|breadcrumb|popup|modal|masthead|toolbar|pagination|byline-share|recirc|editsection/ }
    static var likely: Regex<Substring> { /(?i)article|body|content|main|post|story|entry|text/ }

    /// A list that is navigation rather than content: a language switcher (links carrying
    /// `hreflang`), or a long run of short items that are nothing but links. Short link lists
    /// ("See also") stay.
    static func isLinkFarm(_ list: XMLElement) -> Bool {
        let items = (list.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localName?.lowercased() == "li" }
        guard items.count >= 5 else { return false }
        let links = ((try? list.nodes(forXPath: ".//a")) ?? []).compactMap { $0 as? XMLElement }
        if links.count >= 5, links.filter({ $0.attribute(forName: "hreflang") != nil || $0.attribute(forName: "lang") != nil }).count * 2 > links.count {
            return true
        }
        let text = items.reduce(0) { $0 + ($1.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).count ?? 0) }
        let linkText = links.reduce(0) { $0 + ($1.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).count ?? 0) }
        return items.count >= 15 && text > 0 && Double(linkText) / Double(text) >= 0.9 && text / items.count < 40
    }

    /// Removes what isn't article text, in place.
    static func clean(_ content: XMLElement) {
        var doomed: [XMLNode] = []
        func visit(_ node: XMLNode) {
            guard let element = node as? XMLElement else {
                if node.kind == .comment { doomed.append(node) }
                return
            }
            let name = element.localName?.lowercased() ?? ""
            let attribute = { (key: String) in element.attribute(forName: key)?.stringValue ?? "" }
            let marker = attribute("class") + " " + attribute("id")
            if dropped.contains(name)
                || ((name == "ul" || name == "ol") && isLinkFarm(element))
                || droppedRoles.contains(attribute("role").lowercased())
                || attribute("aria-hidden") == "true" || element.attribute(forName: "hidden") != nil
                || (element !== content && marker.contains(unlikely) && !marker.contains(likely)) {
                doomed.append(element)
                return
            }
            element.children?.forEach(visit)
        }
        content.children?.forEach(visit)
        for node in doomed { node.detach() }
    }
}

/// Block and inline HTML → Markdown.
struct MarkdownWriter {
    let base: URL
    private(set) var output = ""
    private var listDepth = 0

    init(base: URL) {
        self.base = base
    }

    static func escape(_ text: String) -> String {
        var escaped = ""
        for character in text {
            if "\\`*_[]<".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }

    /// Line starts Markdown would read as structure.
    static func guardLineStart(_ text: String) -> String {
        guard let first = text.first else { return text }
        if "#>+=|~".contains(first) || (first == "-" && text.dropFirst().first.map { $0 == " " || $0 == "-" } != false)
            || text.prefixMatch(of: /\d+[.)](\s|$)/) != nil {
            return "\\" + text
        }
        return text
    }

    mutating func blocks(of element: XMLElement) {
        for child in element.children ?? [] { block(child) }
    }

    private mutating func paragraph(_ text: String) {
        let line = text.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return }
        output += line + "\n\n"
    }

    private mutating func block(_ node: XMLNode) {
        guard let element = node as? XMLElement else {
            if node.kind == .text, let text = node.stringValue, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                paragraph(Self.guardLineStart(inline(node)))
            }
            return
        }
        switch element.localName?.lowercased() ?? "" {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let level = Int(element.localName!.dropFirst())!
            let text = inline(element).trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { output += String(repeating: "#", count: level) + " " + text + "\n\n" }
        case "p":
            paragraph(Self.guardLineStart(inline(element)))
        case "ul", "ol":
            list(element, ordered: element.localName?.lowercased() == "ol")
            if listDepth == 0 { output += "\n" }
        case "blockquote":
            var inner = MarkdownWriter(base: base)
            inner.blocks(of: element)
            let quoted = inner.output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
            if !quoted.isEmpty { output += quoted + "\n\n" }
        case "pre":
            let code = (element.stringValue ?? "").trimmingCharacters(in: .newlines)
            var fence = "```"
            while code.contains(fence) { fence += "`" }
            output += fence + "\n" + code + "\n" + fence + "\n\n"
        case "hr":
            output += "---\n\n"
        case "table":
            table(element)
        case "img":
            if let image = image(element) { output += image + "\n\n" }
        case "figure":
            for child in element.children ?? [] {
                if (child as? XMLElement)?.localName?.lowercased() == "figcaption" {
                    let caption = inline(child).trimmingCharacters(in: .whitespaces)
                    if !caption.isEmpty { output += "*" + caption + "*\n\n" }
                } else {
                    block(child)
                }
            }
        case "br":
            break
        default:
            // Containers (div, section, header inside the article…): an element with only inline
            // children is one paragraph; otherwise its children are blocks.
            if (element.children ?? []).allSatisfy(Self.isInline) {
                paragraph(Self.guardLineStart(inline(element)))
            } else {
                blocks(of: element)
            }
        }
    }

    static let inlineNames: Set<String> = ["a", "abbr", "b", "bdi", "bdo", "cite", "code", "data", "dfn", "em", "i", "kbd", "mark", "q",
                                           "s", "samp", "small", "span", "strong", "sub", "sup", "time", "u", "var", "br", "wbr", "del", "ins", "font", "img"]

    static func isInline(_ node: XMLNode) -> Bool {
        guard let element = node as? XMLElement else { return true }
        return inlineNames.contains(element.localName?.lowercased() ?? "")
    }

    private mutating func list(_ element: XMLElement, ordered: Bool) {
        var number = Int(element.attribute(forName: "start")?.stringValue ?? "") ?? 1
        for child in element.children ?? [] {
            guard let item = child as? XMLElement, item.localName?.lowercased() == "li" else { continue }
            let marker = ordered ? "\(number). " : "- "
            number += 1
            let indent = String(repeating: "  ", count: listDepth)
            let text = (item.children ?? []).filter(Self.isInline).map { inline($0) }.joined().trimmingCharacters(in: .whitespaces)
            output += indent + marker + text + "\n"
            for nested in item.children ?? [] {
                guard let nestedList = nested as? XMLElement, ["ul", "ol"].contains(nestedList.localName?.lowercased() ?? "") else { continue }
                listDepth += 1
                list(nestedList, ordered: nestedList.localName?.lowercased() == "ol")
                listDepth -= 1
            }
        }
    }

    private mutating func table(_ element: XMLElement) {
        let rows = ((try? element.nodes(forXPath: ".//tr")) ?? []).compactMap { $0 as? XMLElement }
        let cells = rows.map { row in
            (row.children ?? []).compactMap { $0 as? XMLElement }.filter { ["td", "th"].contains($0.localName?.lowercased() ?? "") }
                .map { inline($0).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "|", with: "\\|") }
        }.filter { !$0.isEmpty }
        guard let width = cells.map(\.count).max(), width > 0 else { return }
        let padded = cells.map { $0 + Array(repeating: "", count: width - $0.count) }
        output += "| " + padded[0].joined(separator: " | ") + " |\n"
        output += "|" + String(repeating: " --- |", count: width) + "\n"
        for row in padded.dropFirst() { output += "| " + row.joined(separator: " | ") + " |\n" }
        output += "\n"
    }

    private func image(_ element: XMLElement) -> String? {
        guard let source = element.attribute(forName: "src")?.stringValue, let url = webURL(source) else { return nil }
        let alt = Self.escape(element.attribute(forName: "alt")?.stringValue ?? "")
        return "![\(alt)](<\(url.absoluteString)>)"
    }

    /// Public http(s) and mailto only: a previewer may load images and follow links later, so
    /// nothing pointing at this Mac or the local network is written as a link.
    private func webURL(_ reference: String) -> URL? {
        guard let url = URL(string: reference.trimmingCharacters(in: .whitespaces), relativeTo: base)?.absoluteURL else { return nil }
        switch url.scheme?.lowercased() {
        case "mailto": return url
        case "http", "https": return BridgeURLPolicy.isPublicWebURL(url) ? url : nil
        default: return nil
        }
    }

    /// Inline content, whitespace collapsed as a browser would.
    private func inline(_ node: XMLNode) -> String {
        guard let element = node as? XMLElement else {
            guard node.kind == .text else { return "" }
            let text = (node.stringValue ?? "").replacing(/\s+/, with: " ")
            return Self.escape(text)
        }
        let content = { (element.children ?? []).map { inline($0) }.joined() }
        switch element.localName?.lowercased() ?? "" {
        case "br": return "  \n"
        case "strong", "b": return wrap(content(), "**")
        case "em", "i", "cite": return wrap(content(), "*")
        case "code", "kbd", "samp":
            let code = (element.stringValue ?? "").replacing(/\s+/, with: " ")
            guard !code.isEmpty else { return "" }
            // One backtick more than the longest run inside, so the span can't be closed early.
            let longest = code.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
            let fence = String(repeating: "`", count: longest + 1)
            let padded = code.hasPrefix("`") || code.hasSuffix("`") ? " \(code) " : code
            return fence + padded + fence
        case "a":
            let text = content().trimmingCharacters(in: .whitespaces)
            guard let href = element.attribute(forName: "href")?.stringValue, let url = webURL(href), !text.isEmpty else { return content() }
            return "[\(text)](<\(url.absoluteString)>)"
        case "img":
            return image(element) ?? ""
        case "script", "style", "noscript", "template", "svg", "button":
            return ""
        default:
            return (element.children ?? []).map { inline($0) }.joined()
        }
    }

    private func wrap(_ text: String, _ marker: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return text }
        // Markers must hug the text: "** bold**" isn't emphasis.
        let leading = text.prefix { $0 == " " }, trailing = String(text.reversed().prefix { $0 == " " })
        return leading + marker + trimmed + marker + trailing
    }
}

extension ArticleConverter {
    /// A file name from the title: no path separators, no leading dot, bounded length.
    static func fileName(_ title: String, url: URL) -> String {
        var name = title.replacing(/[\/:\\\u{0}-\u{1F}]/, with: " ").replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
        while let first = name.first, first == "." || first.isWhitespace { name.removeFirst() }
        if name.isEmpty { name = url.host() ?? "Article" }
        return String(name.prefix(120))
    }
}
