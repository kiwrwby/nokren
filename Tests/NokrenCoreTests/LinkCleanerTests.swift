import Foundation
import Testing
@testable import NokrenCore

/// Real-world link shapes; every token, key and signature in them is synthetic.
struct LinkCleanerTests {
    let cleaner = LinkCleaner()

    /// The cleaned link must mean the same thing: same scheme, host, path and fragment (unless a rule
    /// rewrote them), and the kept query items are exactly the original ones minus the removed names,
    /// in the original order and spelling.
    func expectMeaningKept(_ result: LinkCleaning, sourceLocation: SourceLocation = #_sourceLocation) {
        guard result.unwrapped.isEmpty, let before = URLComponents(string: result.original), let after = URLComponents(string: result.cleaned) else { return }
        #expect(before.scheme == after.scheme && before.host == after.host, sourceLocation: sourceLocation)
        #expect(before.percentEncodedFragment == after.percentEncodedFragment, sourceLocation: sourceLocation)
        let removed = Set(result.removed.map(\.name))
        let expected = (before.percentEncodedQueryItems ?? []).filter { item in
            !removed.contains(item.name.removingPercentEncoding ?? item.name) && !(item.name.isEmpty && item.value == nil)
        }
        #expect((after.percentEncodedQueryItems ?? []) == expected, sourceLocation: sourceLocation)
    }

    func clean(_ link: String, sourceLocation: SourceLocation = #_sourceLocation) -> LinkCleaning {
        let result = cleaner.clean(link)
        expectMeaningKept(result, sourceLocation: sourceLocation)
        return result
    }

    // MARK: Tracking parameters

    @Test func removesCommonTrackingAndKeepsEverythingElse() {
        let result = clean("https://example.com/article?id=42&utm_source=newsletter&utm_medium=email&fbclid=IwAR0abcDEF#section-2")
        #expect(result.cleaned == "https://example.com/article?id=42#section-2")
        #expect(result.status == .cleaned)
        #expect(result.removed.map(\.name) == ["utm_source", "utm_medium", "fbclid"])
        #expect(result.removed.allSatisfy { $0.rule == "Tracking" })
    }

    @Test func dropsTheQuestionMarkWhenNothingIsLeft() {
        #expect(clean("https://example.com/p?gclid=Cj0KCQ&utm_campaign=spring").cleaned == "https://example.com/p")
    }

    @Test func reportsAlreadyCleanLinks() {
        let result = clean("https://example.com/a?id=1&sort=new#top")
        #expect(result.status == .clean)
        #expect(result.cleaned == result.original)
        #expect(result.removed.isEmpty)
    }

    @Test func keepsUnknownParameters() {
        let result = clean("https://shop.example/catalog?ref_id=7&campaign=summer&page=2")
        #expect(result.status == .clean)
    }

    // MARK: Sites

    @Test func youTubeKeepsVideoPlaylistIndexAndTimestamp() {
        let watch = clean("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL590L5WQmH8fJ54F369BLDSqIwcs-TCfs&index=3&t=42s&si=AbCdEf12345&feature=share&pp=ygUJcmljayByb2xs")
        #expect(watch.cleaned == "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL590L5WQmH8fJ54F369BLDSqIwcs-TCfs&index=3&t=42s")
        #expect(watch.removed.allSatisfy { $0.rule == "YouTube" })
        #expect(clean("https://youtu.be/dQw4w9WgXcQ?si=XyZ123&t=10").cleaned == "https://youtu.be/dQw4w9WgXcQ?t=10")
        #expect(clean("https://music.youtube.com/playlist?list=OLAK5uy_example&si=abc").cleaned == "https://music.youtube.com/playlist?list=OLAK5uy_example")
    }

    @Test func searchEnginesKeepTheQuery() {
        let google = clean("https://www.google.com/search?q=swift+concurrency&sca_esv=abc123&ei=xYz&ved=0ahUKEwi&oq=swift+conc&gs_lp=Egdn&sclient=gws-wiz&tbm=isch&start=10")
        #expect(google.cleaned == "https://www.google.com/search?q=swift+concurrency&tbm=isch&start=10")
        #expect(clean("https://www.google.co.uk/search?q=tea&ei=abc").cleaned == "https://www.google.co.uk/search?q=tea")
        // The Google Search rule is path-scoped: other Google products keep their parameters.
        #expect(clean("https://docs.google.com/document/d/1AbC/edit?ei=keep&usp=sharing").status == .clean)
        let bing = clean("https://www.bing.com/search?q=swift&form=QBLH&sp=-1&pq=swi&sc=8-3&qs=n&sk=&cvid=0A1B2C")
        #expect(bing.cleaned == "https://www.bing.com/search?q=swift")
        #expect(clean("https://yandex.ru/search/?text=погода&lr=213&clid=2270455").cleaned == "https://yandex.ru/search/?text=погода&lr=213")
    }

    @Test func shopsAndSocialLinks() {
        #expect(clean("https://www.amazon.com/Some-Product/dp/B0EXAMPLE1/ref=sr_1_3?crid=2ABCDEF&keywords=usb+c+cable&qid=1700000000&sprefix=usb%2Caps%2C150&sr=8-3&th=1").cleaned
            == "https://www.amazon.com/Some-Product/dp/B0EXAMPLE1?keywords=usb+c+cable&th=1")
        #expect(clean("https://www.amazon.de/dp/B0EXAMPLE2/ref=cm_sw_r_cp_api").cleaned == "https://www.amazon.de/dp/B0EXAMPLE2")
        #expect(clean("https://x.com/someone/status/1234567890?s=20&t=AbCdEfGh").cleaned == "https://x.com/someone/status/1234567890")
        #expect(clean("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC?si=abc123def").cleaned == "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC")
        #expect(clean("https://www.instagram.com/p/C0abcdEFG/?igsh=MWQ1ZGUxMzBkMA==").cleaned == "https://www.instagram.com/p/C0abcdEFG/")
        // Site rules stay on their site: `t` is a timestamp elsewhere, `s` a search term.
        #expect(clean("https://example.com/player?t=90&s=term").status == .clean)
    }

    // MARK: Links that must stay untouched

    @Test func signedDownloadLinksAreSkipped() {
        let signed = [
            "https://bucket.s3.amazonaws.com/build.zip?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIAEXAMPLE%2F20261122%2Fus-east-1%2Fs3%2Faws4_request&X-Amz-Date=20261122T000000Z&X-Amz-Expires=3600&X-Amz-SignedHeaders=host&X-Amz-Signature=0123456789abcdef&utm_source=mail",
            "https://storage.googleapis.com/bucket/file.bin?X-Goog-Algorithm=GOOG4-RSA-SHA256&X-Goog-Credential=svc%40example.iam&X-Goog-Signature=abcdef&utm_medium=email",
            "https://d111111abcdef8.cloudfront.net/video.mp4?Expires=1900000000&Signature=AbC~dEf__&Key-Pair-Id=K2EXAMPLE&utm_campaign=x",
            "https://account.blob.core.windows.net/c/report.pdf?sv=2022-11-02&ss=b&srt=o&sp=r&se=2026-12-01T00:00:00Z&sig=AbCdEf%3D&utm_source=teams",
            "https://app.example.com/download/42?expires=1900000000&signature=4f1c2e&utm_source=email",
        ]
        for link in signed {
            let result = clean(link)
            #expect(result.status == .skipped, "\(link)")
            #expect(result.cleaned == link)
            #expect(!result.warnings.isEmpty)
        }
    }

    @Test func authenticationLinksAreSkipped() {
        for link in [
            "https://app.example.com/login/magic?token=synthetic-token-123&utm_source=email",
            "https://example.com/oauth/callback?code=synthetic-code&state=synthetic-state&utm_source=x",
            "https://example.com/reset?reset_token=abc&fbclid=IwAR1",
            "https://user:synthetic-pass@example.com/private?utm_source=x",
            "https://maps.example.com/embed?key=AIzaSyEXAMPLE&utm_source=x",
        ] {
            let result = clean(link)
            #expect(result.status == .skipped, "\(link)")
            #expect(result.cleaned == link)
        }
        // `code` alone (a promo code, a country) is ordinary.
        #expect(clean("https://shop.example/?code=SPRING&utm_source=x").cleaned == "https://shop.example/?code=SPRING")
    }

    @Test func exceptionsAndCustomParameters() {
        let custom = LinkCleaner(rules: LinkRules.standard.adding(exceptions: [" Example.com "], parameters: ["ref", "campaign_*", ""]))
        let excepted = custom.clean("https://shop.example.com/item?utm_source=x")
        #expect(excepted.status == .skipped)
        #expect(excepted.cleaned == "https://shop.example.com/item?utm_source=x")
        #expect(custom.clean("https://blog.example.org/post?ref=hn&campaign_id=5&page=2").cleaned == "https://blog.example.org/post?page=2")
        // Unwrapping a redirect to an excepted host still happens; its own parameters are kept.
        let wrapped = custom.clean("https://l.facebook.com/l.php?u=https%3A%2F%2Fwww.example.com%2F%3Futm_source%3Dfb&h=AT0abc")
        #expect(wrapped.cleaned == "https://www.example.com/?utm_source=fb")
        #expect(wrapped.status == .cleaned)
    }

    @Test func reviewRegressions() {
        // LinkedIn's `midToken` is tracking, not a credential, even though it ends in "token".
        #expect(clean("https://www.linkedin.com/posts/someone_activity-1?utm_source=share&midToken=AQEexample&trk=public_post").cleaned
            == "https://www.linkedin.com/posts/someone_activity-1")
        // Exceptions accept what people type for a site.
        for typed in ["https://example.com/path", "*.example.com", "www.example.com", "Example.com.", "example.com:8080"] {
            let excepting = LinkCleaner(rules: LinkRules.standard.adding(exceptions: [typed], parameters: []))
            #expect(excepting.clean("https://shop.example.com/?utm_source=x").status == .skipped, "\(typed)")
        }
        // A bare "*" is not "remove everything".
        let star = LinkCleaner(rules: LinkRules.standard.adding(exceptions: [], parameters: ["*", " "]))
        #expect(star.clean("https://example.com/?a=1&b=2").status == .clean)
        // `google.*` means Google's own TLDs, not google.<anything>.<tld>.
        #expect(cleaner.clean("https://google.foo.io/url?q=https%3A%2F%2Fexample.com%2F").unwrapped.isEmpty)
        #expect(clean("https://www.google.xyz.io/search?q=a&ei=b").status == .clean)
        #expect(clean("https://www.google.com.br/search?q=a&ei=b").cleaned == "https://www.google.com.br/search?q=a")
        // An excepted wrapper host isn't unwrapped.
        let keepGoogle = LinkCleaner(rules: LinkRules.standard.adding(exceptions: ["google.com"], parameters: []))
        #expect(keepGoogle.clean("https://www.google.com/url?q=https%3A%2F%2Fexample.com%2F").unwrapped.isEmpty)
        // Reddit's outbound wrapper carries the post id in the path.
        #expect(cleaner.clean("https://out.reddit.com/t3_abc123?url=https%3A%2F%2Fexample.com%2Fa&token=AQAA&app_name=web").cleaned == "https://example.com/a")
        // eBay `hash` points at the item; Yandex `from` is navigation outside search.
        #expect(clean("https://www.ebay.com/itm/123?hash=item1c&_trksid=p2").cleaned == "https://www.ebay.com/itm/123?hash=item1c")
        #expect(clean("https://yandex.ru/maps/?from=tabbar&ll=37.6,55.7").status == .clean)
    }

    // MARK: Redirect wrappers

    @Test func unwrapsRedirectsWithoutNetwork() {
        let google = cleaner.clean("https://www.google.com/url?sa=t&rct=j&q=&esrc=s&source=web&cd=&ved=2ahUKEw&url=https%3A%2F%2Fexample.com%2Fpage%3Fid%3D7%26utm_source%3Dgoogle&usg=AOvVaw0")
        #expect(google.cleaned == "https://example.com/page?id=7")
        #expect(google.unwrapped == ["www.google.com"])
        #expect(cleaner.clean("https://l.facebook.com/l.php?u=https%3A%2F%2Fexample.org%2Fnews%3Ffbclid%3DIwAR123&h=AT0abc").cleaned == "https://example.org/news")
        #expect(cleaner.clean("https://duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2F&rut=abc").cleaned == "https://example.com/")
        #expect(cleaner.clean("https://www.youtube.com/redirect?event=video_description&redir_token=QUFFLUhq&q=https%3A%2F%2Fexample.com%2Fshop&v=abc").cleaned == "https://example.com/shop")
        #expect(cleaner.clean("https://www.google.com/amp/s/www.example.com/news/story.amp.html?utm_source=x").cleaned == "https://www.example.com/news/story.amp.html")
        let vk = cleaner.clean("https://vk.com/away.php?to=https%3A%2F%2Fexample.ru%2F%D0%BF%D1%83%D1%82%D1%8C%3Fid%3D1&cc_key=")
        #expect(URLComponents(string: vk.cleaned)?.host == "example.ru")
        #expect(URLComponents(string: vk.cleaned)?.path == "/путь")
        #expect(URLComponents(string: vk.cleaned)?.query == "id=1")
    }

    @Test func unwrapsBingBase64AndNestedWrappers() {
        let target = "https://example.com/page?utm_source=bing&id=5"
        let encoded = "a1" + Data(target.utf8).base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
        let bing = cleaner.clean("https://www.bing.com/ck/a?!&&p=abc&ptn=3&u=\(encoded)&ntb=1")
        #expect(bing.cleaned == "https://example.com/page?id=5")
        let inner = "https://l.facebook.com/l.php?u=" + "https://example.net/x?fbclid=1".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let nested = cleaner.clean("https://www.google.com/url?q=" + inner.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
        #expect(nested.cleaned == "https://example.net/x")
        #expect(nested.unwrapped == ["www.google.com", "l.facebook.com"])
    }

    @Test func wrappersWithoutAWebDestinationStayPut() {
        for link in ["https://www.google.com/url?q=javascript%3Aalert(1)", "https://www.google.com/url?q=", "https://vk.com/away.php?to=not%20a%20link"] {
            let result = cleaner.clean(link)
            #expect(result.cleaned == link, "\(link)")
            #expect(result.unwrapped.isEmpty)
        }
    }

    // MARK: Input shapes

    @Test func rejectsWhatIsNotASingleWebLink() {
        for text in ["", "not a url", "ftp://example.com/?utm_source=x", "https://", "javascript:alert(1)", "https://exa mple.com/?utm_source=x", "https://a.com https://b.com", "mailto:someone@example.com"] {
            let result = cleaner.clean(text)
            #expect(result.status == .invalid, "\(text)")
            #expect(result.cleaned == result.original)
        }
    }

    @Test func keepsEncodingUnicodeOrderAndDuplicates() {
        #expect(clean("https://пример.рф/путь?utm_source=x&q=%D0%BF%D1%80%D0%B8%D0%B2%D0%B5%D1%82").cleaned == "https://пример.рф/путь?q=%D0%BF%D1%80%D0%B8%D0%B2%D0%B5%D1%82")
        #expect(clean("https://example.com/?b=2&utm_source=x&a=1&b=3").cleaned == "https://example.com/?b=2&a=1&b=3")
        let duplicates = clean("https://example.com/?utm_source=a&id=1&UTM_SOURCE=b&utm%5Fsource=c")
        #expect(duplicates.cleaned == "https://example.com/?id=1")
        #expect(duplicates.removed.reduce(0) { $0 + $1.count } == 3)
        #expect(clean("https://example.com/s?q=a+b%20c&utm_source=x").cleaned == "https://example.com/s?q=a+b%20c")
        #expect(clean("https://example.com/?%ZZ=1&utm_source=x").cleaned == "https://example.com/?%ZZ=1")
        #expect(clean("  https://example.com/?utm_source=x \n").cleaned == "https://example.com/")
    }

    @Test func leavesFragmentsAlone() {
        #expect(clean("https://example.com/docs?utm_source=x#:~:text=hello%20world").cleaned == "https://example.com/docs#:~:text=hello%20world")
        // An SPA route in the fragment isn't a query; nothing is removed from it.
        #expect(clean("https://example.com/#/route?utm_source=x").status == .clean)
    }

    @Test func cleaningIsIdempotent() {
        for link in ["https://www.youtube.com/watch?v=abc&si=x&t=5", "https://www.amazon.com/dp/B0X/ref=x?th=1&qid=2", "https://example.com/?utm_source=x&id=1"] {
            let once = cleaner.clean(link).cleaned
            #expect(cleaner.clean(once).status == .clean, "\(link)")
        }
    }
}

/// Fake pasteboard: counts writes so tests can prove nothing was written.
private final class FakePasteboard: LinkPasteboard {
    var changeCount = 1
    var itemCount = 1
    var types = ["public.utf8-plain-text"]
    var contents: String?
    var writes: [(link: String, asURL: Bool)] = []
    var onRead: (() -> Void)?

    func copy(_ text: String, types: [String] = ["public.utf8-plain-text"]) {
        contents = text
        self.types = types
        changeCount += 1
    }

    func string() -> String? {
        onRead?()
        return contents
    }

    func write(link: String, asURL: Bool) -> Int {
        writes.append((link, asURL))
        contents = link
        changeCount += 1
        return changeCount
    }
}

struct ClipboardLinkCleanerTests {
    let cleaner = LinkCleaner()

    @Test func leavesWhatWasCopiedBeforeItWasSwitchedOn() {
        let pasteboard = FakePasteboard()
        pasteboard.copy("https://example.com/?utm_source=x")
        let watcher = ClipboardLinkCleaner(startingAt: pasteboard.changeCount)
        #expect(!watcher.hasNewChange(pasteboard))
        #expect(watcher.process(pasteboard, cleaner: cleaner) == .noChange)
        #expect(pasteboard.writes.isEmpty)
    }

    @Test func cleansOnceAndIgnoresItsOwnWrite() {
        let pasteboard = FakePasteboard()
        let watcher = ClipboardLinkCleaner(startingAt: pasteboard.changeCount)
        pasteboard.copy("https://example.com/?id=1&utm_source=x", types: ["public.utf8-plain-text", "public.url"])
        #expect(watcher.hasNewChange(pasteboard))
        guard case .cleaned(let result) = watcher.process(pasteboard, cleaner: cleaner) else {
            Issue.record("expected cleaning")
            return
        }
        #expect(result.cleaned == "https://example.com/?id=1")
        #expect(pasteboard.writes.count == 1)
        #expect(pasteboard.writes.first?.asURL == true)
        // The write bumped the change count; it must not look like a new copy.
        #expect(!watcher.hasNewChange(pasteboard))
        #expect(watcher.process(pasteboard, cleaner: cleaner) == .noChange)
        // Copying the same dirty link again is a new change and is cleaned again, once.
        pasteboard.copy("https://example.com/?id=1&utm_source=x")
        _ = watcher.process(pasteboard, cleaner: cleaner)
        _ = watcher.process(pasteboard, cleaner: cleaner)
        #expect(pasteboard.writes.count == 2)
    }

    @Test func neverWritesWhenNothingWasRemoved() {
        let pasteboard = FakePasteboard()
        let watcher = ClipboardLinkCleaner(startingAt: pasteboard.changeCount)
        for text in ["https://example.com/?id=1", "https://bucket.s3.amazonaws.com/f?X-Amz-Signature=abc&utm_source=x", "just some words", "https://a.com/?utm_source=x and more text"] {
            pasteboard.copy(text)
            _ = watcher.process(pasteboard, cleaner: cleaner)
        }
        #expect(pasteboard.writes.isEmpty)
    }

    @Test func skipsSecretsRichContentAndMultipleItems() {
        let pasteboard = FakePasteboard()
        let watcher = ClipboardLinkCleaner(startingAt: pasteboard.changeCount)
        let dirty = "https://example.com/?utm_source=x"
        pasteboard.copy(dirty, types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"])
        #expect(watcher.process(pasteboard, cleaner: cleaner) == .ignored("marked org.nspasteboard.ConcealedType"))
        pasteboard.copy(dirty, types: ["public.utf8-plain-text", "public.html"])
        #expect(watcher.process(pasteboard, cleaner: cleaner) == .ignored("carries public.html"))
        pasteboard.copy(dirty, types: ["public.png"])
        #expect(watcher.process(pasteboard, cleaner: cleaner) == .ignored("no plain text"))
        pasteboard.copy(dirty)
        pasteboard.itemCount = 2
        #expect(watcher.process(pasteboard, cleaner: cleaner) == .ignored("more than one item"))
        #expect(pasteboard.writes.isEmpty)
    }

    @Test func neverOverwritesAChangeThatHappenedWhileReading() {
        let pasteboard = FakePasteboard()
        let watcher = ClipboardLinkCleaner(startingAt: pasteboard.changeCount)
        pasteboard.copy("https://example.com/?utm_source=x")
        pasteboard.onRead = { pasteboard.changeCount += 1 }
        #expect(watcher.process(pasteboard, cleaner: cleaner) == .ignored("changed during processing"))
        #expect(pasteboard.writes.isEmpty)
        // The newer change is still pending and gets its own turn.
        pasteboard.onRead = nil
        #expect(watcher.hasNewChange(pasteboard))
    }
}
