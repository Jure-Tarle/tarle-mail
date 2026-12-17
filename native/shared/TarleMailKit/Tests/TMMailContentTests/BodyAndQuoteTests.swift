import Foundation
import Testing

@testable import TMMailContent

struct BodySelectorTests {
    @Test func htmlWinsOverText() {
        #expect(BodySelector.select(from: makeEmail(html: "<p>h</p>", text: "t")) == .html("<p>h</p>"))
    }

    @Test func textIsUsedWithoutHTML() {
        #expect(BodySelector.select(from: makeEmail(html: nil, text: "t")) == .plainText("t"))
        #expect(BodySelector.select(from: makeEmail(html: " \n ", text: "t")) == .plainText("t"))
    }

    @Test func emptyWhenNothingToShow() {
        #expect(BodySelector.select(from: makeEmail()) == .empty)
        #expect(BodySelector.select(from: makeEmail(html: "  ", text: "\n")) == .empty)
        let rendered = MailRenderer.render(makeEmail())
        #expect(bodyContent(rendered).isEmpty)
        #expect(rendered.html.hasPrefix("<!DOCTYPE html><html><head><meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\""))
    }

    @Test func rendererUsesTheSelectedPart() {
        let rendered = MailRenderer.render(makeEmail(html: "<p>from html</p>", text: "from text"))
        #expect(bodyContent(rendered).contains("from html"))
        #expect(!bodyContent(rendered).contains("from text"))
    }
}

/// AC5
struct PlainTextTests {
    @Test func escapesMarkup() {
        let rendered = MailRenderer.render(makeEmail(text: #"<script>alert("x")</script> & <b>bold</b> 'q'"#))
        let body = bodyContent(rendered)
        #expect(body.contains("&lt;script&gt;alert("))
        #expect(body.contains("&lt;/script&gt; &amp; &lt;b&gt;bold&lt;/b&gt; "))
        #expect(!body.contains("<script"))
        #expect(!body.contains("<b>"))
    }

    @Test func linkifiesWebURLs() {
        let rendered = MailRenderer.render(makeEmail(text: "See https://example.test/a?x=1&y=2, or (https://example.test/b). Done."))
        let body = bodyContent(rendered)
        #expect(body.contains(#"<a href="https://example.test/a?x=1&amp;y=2" rel="noopener noreferrer">https://example.test/a?x=1&amp;y=2</a>,"#))
        #expect(body.contains(#"(<a href="https://example.test/b" rel="noopener noreferrer">https://example.test/b</a>)."#))
    }

    @Test func keepsParenthesisInsideURL() {
        let body = bodyContent(MailRenderer.render(makeEmail(text: "https://example.test/wiki/A_(b)")))
        #expect(body.contains(#"href="https://example.test/wiki/A_(b)""#))
    }

    @Test func preservesLineBreaks() {
        let body = bodyContent(MailRenderer.render(makeEmail(text: "one\r\ntwo\n\nthree\rfour")))
        #expect(body.contains("one<br>two<br><br>three<br>four"))
        #expect(body.contains("white-space: pre-wrap"))
    }

    @Test func doesNotLinkDangerousOrBareSchemes() {
        let body = bodyContent(MailRenderer.render(makeEmail(text: "javascript:alert(1) data:text/html,x file:///etc/passwd http:// https://")))
        #expect(!body.contains("<a "))
    }

    @Test func attributeBreakoutInURLIsEscaped() {
        let rendered = MailRenderer.render(makeEmail(text: #"https://example.test/"onmouseover="alert(1)"#))
        let body = bodyContent(rendered)
        // The quote ends the URL; the rest is escaped text, never an attribute.
        #expect(body.contains(#"<a href="https://example.test/" rel="noopener noreferrer">https://example.test/</a>"#))
        #expect(body.components(separatedBy: "<a ").count == 2)
    }

    @Test func noRemoteResourcesFromText() {
        let rendered = MailRenderer.render(makeEmail(text: "https://example.test/pixel.gif"))
        #expect(rendered.remoteResources.isEmpty)
    }
}

struct QuoteDetectorTests {
    private func render(_ html: String) -> RenderedMail { MailRenderer.render(.html(html)) }

    @Test func wrapsBlockquote() {
        let rendered = render("<p>Reply text</p><blockquote><p>Older text</p></blockquote>")
        let body = bodyContent(rendered)
        #expect(rendered.quoteBlockCount == 1)
        #expect(body.contains(#"<details class="tm-quote"><summary class="tm-quote-toggle">Show quoted text</summary><blockquote>"#))
        #expect(body.hasPrefix("<p>Reply text</p>"))
    }

    @Test func wrapsGmailQuoteOnce() {
        let rendered = render("""
            <div>Reply</div><div class="gmail_quote"><div class="gmail_attr">On Mon, Nov 22, 2026 at 10:00 AM Anna &lt;a@example.test&gt; wrote:<br></div>\
            <blockquote class="gmail_quote"><div>Older</div></blockquote></div>
            """)
        #expect(rendered.quoteBlockCount == 1)
        #expect(bodyContent(rendered).components(separatedBy: "<details").count == 2)
    }

    @Test func mergesAttributionLineWithFollowingQuote() {
        let rendered = render("<div>Reply</div><div>On Mon, Nov 22, 2026, Anna wrote:</div><blockquote>Older</blockquote>")
        let body = bodyContent(rendered)
        #expect(rendered.quoteBlockCount == 1)
        #expect(body.contains("</summary><div>On Mon, Nov 22, 2026, Anna wrote:</div><blockquote>Older</blockquote></details>"))
    }

    @Test(arguments: [
        "Am 22.11.2026 um 10:00 schrieb Anna <a@example.test>:", "Le 22 nov. 2026 à 10:00, Anna a écrit :",
        "On pon, 22. stu 2026. u 10:00 Anna napisao je:",
    ])
    func recognizesLocalizedAttribution(line: String) {
        let rendered = render("<p>Reply</p><p>\(HTMLEscaping.escape(line))</p><blockquote>Older</blockquote>")
        #expect(bodyContent(rendered).contains("</summary><p>\(HTMLEscaping.escape(line))</p><blockquote>"))
    }

    @Test func doesNotTreatOrdinaryTextAsAttribution() {
        let rendered = render("<p>Reply</p><p>On the day we spoke</p><blockquote>Older</blockquote>")
        #expect(bodyContent(rendered).contains("<p>On the day we spoke</p><details"))
    }

    @Test func nestedQuotesCollapseAsOneBlock() {
        let rendered = render("<p>Reply</p><blockquote>one<blockquote>two</blockquote></blockquote>")
        #expect(rendered.quoteBlockCount == 1)
        #expect(bodyContent(rendered).components(separatedBy: "<details").count == 2)
    }

    @Test func mailThatIsOnlyAQuoteStaysExpanded() {
        let rendered = render("<blockquote>Forwarded content</blockquote>")
        #expect(rendered.quoteBlockCount == 0)
        #expect(!bodyContent(rendered).contains("<details"))
    }

    @Test func authorCannotInjectDetailsOrMarkerClass() {
        let rendered = render(#"<details class="tm-quote"><summary>x</summary>y</details><p class="tm-quote tm-quote-toggle">z</p>"#)
        let body = bodyContent(rendered)
        #expect(!body.contains("<details"))
        #expect(!body.contains("tm-quote"))
    }

    @Test func customToggleLabelIsEscaped() {
        let rendered = MailRenderer.render(
            .html("<p>Reply</p><blockquote>Older</blockquote>"), options: RenderOptions(quoteToggleLabel: "<b>Zitat</b> anzeigen"))
        #expect(bodyContent(rendered).contains("&lt;b&gt;Zitat&lt;/b&gt; anzeigen</summary>"))
    }
}
