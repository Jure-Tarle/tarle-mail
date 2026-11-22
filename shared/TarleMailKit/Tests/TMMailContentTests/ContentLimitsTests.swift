import Foundation
import SwiftSoup
import Testing

@testable import TMMailContent

/// Bounds on hostile input (quadratic parsing, resource floods) and the leak invariant of the rendered document.
struct ContentLimitsTests {
    /// Generous bound that holds in debug builds; the unbounded parse takes 5 to 26 seconds.
    private static let timeLimit: Duration = .seconds(5)

    private func renderTimed(_ html: String, options: RenderOptions = RenderOptions()) -> (RenderedMail, Duration) {
        var rendered: RenderedMail?
        let elapsed = ContinuousClock().measure { rendered = MailRenderer.render(.html(html), options: options) }
        return (rendered!, elapsed)
    }

    @Test(arguments: [
        String(repeating: "<font><div>", count: 3_000),  // under the tag-count limit, over the unclosed limit
        String(repeating: "<font><div>", count: 10_000),
        String(repeating: "<font><div>", count: 20_000),
        String(repeating: "<b><p>", count: 40_000),
    ])
    func quadraticNestingFallsBackToEscapedText(html: String) {
        let (rendered, elapsed) = renderTimed(html)
        #expect(elapsed < Self.timeLimit)
        #expect(rendered.hasBlockedContent)
        #expect(bodyContent(rendered).hasPrefix("<div>&lt;"))
    }

    @Test func oversizedInputFallsBackToEscapedText() {
        let html = "<p>" + String(repeating: "a", count: HTMLSanitizer.maxInputBytes) + "</p>"
        let (rendered, elapsed) = renderTimed(html)
        #expect(elapsed < Self.timeLimit)
        #expect(rendered.hasBlockedContent)
        #expect(bodyContent(rendered).hasPrefix("<div>&lt;p&gt;"))
    }

    @Test func manyLineBreaksDoNotTriggerTheTagLimit() {
        let text = String(repeating: "line\n", count: 30_000)
        let rendered = MailRenderer.render(.plainText(text))
        #expect(!rendered.hasBlockedContent)
        #expect(bodyContent(rendered).contains("line<br>line"))
    }

    @Test func ordinaryMailStaysUnderTheLimit() {
        let rendered = MailRenderer.render(.html(String(repeating: "<p>x<b>y</b></p>", count: 3_000)))
        #expect(!rendered.hasBlockedContent)
    }

    @Test func manyDistinctImagesAreBoundedAndFast() {
        let html = (0..<20_000).map { #"<img src="https://cdn.example.org/\#($0).png">"# }.joined()
        let (rendered, elapsed) = renderTimed(html)
        #expect(elapsed < Self.timeLimit)
        #expect(rendered.remoteResources.count == RemoteContentOutcome.maxRecordedResources)
        #expect(rendered.hasBlockedContent)
        // Resources that are not listed are neutralized all the same.
        #expect(bodyContent(rendered).range(of: #"\ssrc="https?:"#, options: .regularExpression) == nil)
    }

    // MARK: Leak invariant

    private static let vectors: [String] = [
        #"<video poster="https://evil.test/p.png" src="https://evil.test/v.mp4"></video>"#,
        #"<img lowsrc="https://evil.test/l.png" dynsrc="https://evil.test/d.avi" src="https://evil.test/i.png">"#,
        #"<input type="image" src="https://evil.test/in.png">"#,
        #"<object data="https://evil.test/o.swf"></object>"#,
        #"<link rel="stylesheet" href="https://evil.test/s.css"><p>x</p>"#,
        #"<style>@import url("https://evil.test/i.css"); p { background: url(https://evil.test/b.png) }</style><p>x</p>"#,
        #"<body background="https://evil.test/bg.png"><p>x</p></body>"#,
        #"<svg><image href="https://evil.test/s.png"/><image xlink:href="https://evil.test/x.png"/></svg>"#,
        #"<picture><source srcset="https://evil.test/a.png 1x"><img src="https://evil.test/b.png"></picture>"#,
        #"<p style="background: image-set('https://evil.test/a.png' 1x)">x</p>"#,
        #"<p style="background: -webkit-image-set(url(https://evil.test/a.png) 1x)">x</p>"#,
        #"<p style="cursor: url(https://evil.test/c.cur), auto">x</p>"#,
        #"<p style="background: url(https://evil.test/b.png)">x</p>"#,
        #"<table background="https://evil.test/t.png"><tr><td background="https://evil.test/d.png">x</td></tr></table>"#,
    ]

    private static let urlAttributes = ["src", "srcset", "background", "poster", "data", "href", "lowsrc", "dynsrc", "xlink:href"]

    @Test(arguments: vectors, [false, true])
    func renderedDocumentLeaksNothing(vector: String, allowRemote: Bool) throws {
        let options = RenderOptions(allowRemote: allowRemote, proxy: allowRemote ? makeProxy() : nil)
        let rendered = MailRenderer.render(.html(vector), options: options)
        let document = try SwiftSoup.parse(rendered.html)
        for element in try document.getAllElements().array() where element.tagName().lowercased() != "a" {
            for name in Self.urlAttributes where element.hasAttr(name) {
                let value = try element.attr(name)
                let allowed = value.isEmpty || (allowRemote && value.hasPrefix(proxyOrigin.absoluteString + "/"))
                #expect(allowed, "\(element.tagName()) \(name)=\(value)")
            }
        }
        let body = bodyContent(rendered).lowercased()
        #expect(!body.contains("url("))
        #expect(!body.contains("@import"))
    }

    // MARK: Head

    @Test func headDisablesDNSPrefetch() {
        let rendered = MailRenderer.render(.html("<p>x</p>"))
        #expect(rendered.html.contains(#"<meta http-equiv="x-dns-prefetch-control" content="off">"#))
        let head = rendered.html.components(separatedBy: "</head>")[0]
        #expect(head.contains("x-dns-prefetch-control"))
    }

    // MARK: Hidden ancestors

    @Test func imagesInHiddenAncestorsAreTrackingPixels() {
        let html = """
            <div style="display:none"><img src="https://t.example.org/a.png" width="100" height="100"></div>\
            <div style="visibility: hidden"><p><img src="https://t.example.org/b.png" width="100" height="100"></p></div>\
            <div style="display:block"><img src="https://t.example.org/c.png" width="100" height="100"></div>
            """
        let rendered = MailRenderer.render(.html(html))
        #expect(rendered.trackingPixelCount == 2)
        #expect(rendered.remoteResources.filter(\.isTrackingPixel).map(\.url.lastPathComponent) == ["a.png", "b.png"])
    }

    @Test func hiddenAncestorSearchStopsAfterTenLevels() {
        let nested = String(repeating: "<div>", count: 11) + #"<img src="https://t.example.org/a.png" width="100" height="100">"#
            + String(repeating: "</div>", count: 11)
        let rendered = MailRenderer.render(.html(#"<div style="display:none">"# + nested + "</div>"))
        #expect(rendered.trackingPixelCount == 0)
    }
}
