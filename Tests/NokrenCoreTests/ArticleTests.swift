import Foundation
import Testing
@testable import NokrenCore

@Suite struct ArticleTests {
    static let page = """
    <!doctype html><html><head><title>Ignored &mdash; Site</title>
    <meta property="og:title" content="Tide Tables Explained">
    <script>window.track('pageview')</script><style>body{}</style></head>
    <body>
    <nav class="site-nav"><ul><li><a href="/">Home</a></li><li><a href="/news">News</a></li></ul></nav>
    <header class="masthead"><a href="/">The Coastal Gazette</a></header>
    <div class="ad-slot advert">BUY NOW buy now buy now</div>
    <article class="post">
      <ul class="languages"><li><a href="https://de.example/" hreflang="de" lang="de">Deutsch</a></li><li><a href="https://fr.example/" hreflang="fr" lang="fr">Français</a></li>
        <li><a href="https://es.example/" hreflang="es" lang="es">Español</a></li><li><a href="https://it.example/" hreflang="it" lang="it">Italiano</a></li><li><a href="https://nl.example/" hreflang="nl" lang="nl">Nederlands</a></li></ul>
      <h1>Tide Tables Explained</h1>
      <p>Tides rise and fall twice a day on most coasts, and the <strong>tide table</strong> lists when, with heights in metres.
         Reading one takes a minute, once you know which columns matter.</p>
      <h2>Reading the columns</h2>
      <p>The first column is the time, the second the height. A <em>spring tide</em> follows a new or full moon;
         a neap tide follows a quarter moon. See <a href="/glossary#neap">the glossary</a> or
         <a href="javascript:alert(1)">this trick</a>.</p>
      <ul><li>High water: the peak.</li><li>Low water: the trough.<ul><li>Datum: the reference level.</li></ul></li></ul>
      <pre><code>time  height
    06:12 4.1 m</code></pre>
      <table><tr><th>Time</th><th>Height</th></tr><tr><td>06:12</td><td>4.1 m</td></tr><tr><td>12:30</td><td>0.9 | m</td></tr></table>
      <figure><img src="/img/chart.png" alt="Tide chart"><figcaption>A week of tides.</figcaption></figure>
      <p>1. This line starts like a list item but is prose, and *these* stars are literal, as is &lt;b&gt;.</p>
      <div class="share-buttons"><a href="https://twitter.example/share">Share</a></div>
      <aside>Related: Fishing reports</aside>
      <section id="comments"><p>First comment that should never reach the Markdown, long enough to look like prose, really.</p></section>
    </article>
    <footer>© Coastal Gazette</footer>
    </body></html>
    """

    @Test func mainContentBecomesCleanMarkdown() throws {
        let article = try ArticleConverter.markdown(html: Data(Self.page.utf8), pageURL: URL(string: "https://news.example/tides/2026")!, title: "Tide Tables Explained - The Coastal Gazette")
        let markdown = article.markdown
        #expect(article.title == "Tide Tables Explained")
        #expect(markdown.hasPrefix("# Tide Tables Explained\n\n<https://news.example/tides/2026>\n\n"))
        #expect(markdown.components(separatedBy: "# Tide Tables Explained").count == 2, "title heading not repeated")
        #expect(markdown.contains("## Reading the columns"))
        #expect(markdown.contains("**tide table**") && markdown.contains("*spring tide*"))
        #expect(markdown.contains("[the glossary](<https://news.example/glossary#neap>)"))
        #expect(!markdown.contains("javascript:") && markdown.contains("this trick"))
        #expect(markdown.contains("- High water: the peak.\n- Low water: the trough.\n  - Datum: the reference level."))
        #expect(markdown.contains("```\ntime  height\n06:12 4.1 m\n```"))
        #expect(markdown.contains("| Time | Height |\n| --- | --- |\n| 06:12 | 4.1 m |\n| 12:30 | 0.9 \\| m |"))
        #expect(markdown.contains("![Tide chart](<https://news.example/img/chart.png>)") && markdown.contains("*A week of tides.*"))
        #expect(markdown.contains("\\1. This line") && markdown.contains("\\*these\\*") && markdown.contains("\\<b>"))
        for junk in ["Deutsch", "Français", "Gazette", "Home", "BUY NOW", "Coastal Gazette", "Share", "Fishing reports", "First comment", "pageview", "body{}"] {
            #expect(!markdown.contains(junk), "\(junk) leaked")
        }
    }

    @Test func hostilePagesCantInjectLinks() throws {
        let page = """
        <html><body><article><h1>Notes</h1>
        <p>Inline code can't close itself early: <code>`` [x](file:///etc/passwd) ``</code> and the paragraph goes on long enough to be an article.</p>
        <p>Local targets stay text: <a href="http://127.0.0.1:8080/admin">router</a>, <a href="http://192.168.1.1/">lan</a>,
           <a href="file:///etc/passwd">file</a>, <a href="https://example.com/ok">public</a>, more words so this counts as prose for sure.</p>
        <p><img src="http://localhost:3000/pixel.png" alt="tracker"><img src="data:image/png;base64,AAAA" alt="inline"></p>
        <p>Closing paragraph with enough words to pass the article threshold of forty words in total across the page body text.</p>
        </article></body></html>
        """
        let markdown = try ArticleConverter.markdown(html: Data(page.utf8), pageURL: URL(string: "https://notes.example/a")!, title: "").markdown
        #expect(markdown.contains("```` `` [x](file:///etc/passwd) `` ````") || markdown.contains("``` `` [x](file:///etc/passwd) `` ```"), "\(markdown)")
        #expect(!markdown.contains("](<file:") && !markdown.contains("](<http://127.0.0.1") && !markdown.contains("](<http://192.168"))
        #expect(!markdown.contains("localhost") && !markdown.contains("data:image"))
        #expect(markdown.contains("[public](<https://example.com/ok>)") && markdown.contains("router") && markdown.contains("lan"))
    }

    @Test func pagesWithoutAnArticleAreRefused() {
        let menu = "<html><body><nav><a href='/a'>A</a><a href='/b'>B</a></nav><p>Hi.</p></body></html>"
        #expect(throws: ArticleError.noArticle) {
            try ArticleConverter.markdown(html: Data(menu.utf8), pageURL: URL(string: "https://a.example")!, title: "x")
        }
    }

    @Test func savingWritesOneFileWithoutOverwritingAndDropsTheStagedHTML() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "nokren-article-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var outputs: [String] = []
        for _ in 0..<2 {
            let staged = folder.appending(path: "page-\(UUID().uuidString).html")
            try Data(Self.page.utf8).write(to: staged)
            let request = ArticleConversionRequest(source: staged, pageURL: URL(string: "https://news.example/tides")!, title: "Tides: a/b guide",
                                                   destinationDirectory: folder.appending(path: "out"))
            let outcome = try await ArticleConverter().run(request) { _ in }
            outputs.append(outcome.outputs[0].lastPathComponent)
            #expect(!FileManager.default.fileExists(atPath: staged.path))
        }
        // The article's own <h1> names the file, not the tab title.
        #expect(outputs == ["Tide Tables Explained.md", "Tide Tables Explained 2.md"])
    }

    @Test func fileNamesAreSafe() {
        let url = URL(string: "https://a.example/x")!
        #expect(ArticleConverter.fileName("Tides: a/b guide", url: url) == "Tides a b guide")
        #expect(ArticleConverter.fileName("../../.ssh/config", url: url) == "ssh config")
        #expect(ArticleConverter.fileName("   ", url: url) == "a.example")
    }

    @Test func pdfFetchRefusesLocalTargetsAndChecksTheHeader() async {
        let fetcher = WebDocumentFetcher()
        let target = FileManager.default.temporaryDirectory.appending(path: "nokren-fetch-\(UUID().uuidString).pdf")
        for url in ["http://127.0.0.1:9/a.pdf", "http://localhost/a.pdf", "http://192.168.1.1/a.pdf"] {
            await #expect(throws: WebDocumentError.self) { try await fetcher.fetch(URL(string: url)!, to: target) { _ in } }
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(WebDocumentFetcher.looksLikePDF(Data("\n\n%PDF-1.7\n".utf8)))
        #expect(!WebDocumentFetcher.looksLikePDF(Data("<html>".utf8)))
        #expect(WebDocumentFetcher.fileName(for: URL(string: "https://a.example/papers/Some%20Paper.pdf?x=1")!) == "Some Paper.pdf")
        #expect(!WebDocumentFetcher.fileName(for: URL(string: "https://a.example/..%2F..%2Fetc.pdf")!).contains("/"))
        #expect(WebDocumentFetcher.fileName(for: URL(string: "https://a.example/")!) == "a.example.pdf")
    }
}
