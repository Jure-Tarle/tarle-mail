import Foundation
import Testing

@testable import TMMailContent

struct RemoteContentTests {
    private let html = """
        <p>Hello</p><img src="https://cdn.example.org/logo.png" width="120" height="40">\
        <table background="https://cdn.example.org/bg.png"><tr><td>x</td></tr></table>\
        <img src="https://cdn.example.org/a.png" srcset="https://cdn.example.org/a2.png 2x, https://cdn.example.org/a3.png 3x">
        """

    // AC2
    @Test func remoteImagesAreBlockedByDefault() {
        let rendered = MailRenderer.render(.html(html))
        let body = bodyContent(rendered)
        #expect(!rendered.remoteContentLoaded)
        #expect(rendered.remoteResources.map(\.url.absoluteString).contains("https://cdn.example.org/logo.png"))
        #expect(rendered.remoteResources.count == 5)
        #expect(rendered.remoteResources.contains { $0.kind == .background })
        #expect(rendered.remoteResources.contains { $0.kind == .srcset })
        #expect(body.range(of: #"\ssrc="https?:"#, options: .regularExpression) == nil)
        #expect(body.range(of: #"\ssrcset=""#, options: .regularExpression) == nil)
        #expect(body.range(of: #"\sbackground=""#, options: .regularExpression) == nil)
        #expect(body.contains(#"data-tm-remote-src="https://cdn.example.org/logo.png""#))
        #expect(rendered.contentSecurityPolicy == "default-src 'none'; img-src data: cid:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'")
    }

    @Test func allowingWithoutProxyStaysBlocked() {
        let rendered = MailRenderer.render(.html(html), options: RenderOptions(allowRemote: true, proxy: nil))
        #expect(!rendered.remoteContentLoaded)
        #expect(!bodyContent(rendered).contains(#" src="https://cdn"#))
    }

    @Test func proxyWithoutApprovalStaysBlocked() {
        let rendered = MailRenderer.render(.html(html), options: RenderOptions(allowRemote: false, proxy: makeProxy()))
        #expect(!rendered.remoteContentLoaded)
        #expect(!rendered.contentSecurityPolicy.contains("mail.example.test"))
        #expect(!bodyContent(rendered).contains("mail.example.test"))
    }

    @Test func approvedImagesGoThroughTheProxyOnly() {
        let rendered = MailRenderer.render(.html(html), options: RenderOptions(allowRemote: true, proxy: makeProxy()))
        let body = bodyContent(rendered)
        #expect(rendered.remoteContentLoaded)
        #expect(body.contains(#"src="https://mail.example.test/api/v1/remote-images?url=https://cdn.example.org/logo.png""#))
        #expect(body.contains(#"background="https://mail.example.test/api/v1/remote-images?url=https://cdn.example.org/bg.png""#))
        #expect(body.contains("https://mail.example.test/api/v1/remote-images?url=https://cdn.example.org/a2.png 2x"))
        // No attribute may point at the original host.
        #expect(body.range(of: #"(src|srcset|background)="https://cdn\.example\.org"#, options: .regularExpression) == nil)
        #expect(body.range(of: #"(src|background)="[^"]*"[^>]*\ssrc="https://cdn"#, options: .regularExpression) == nil)
        #expect(rendered.contentSecurityPolicy.contains("img-src data: cid: https://mail.example.test;"))
        #expect(rendered.html.contains("img-src data: cid: https://mail.example.test;"))
    }

    @Test func proxyAnswerOutsideItsOriginIsRejected() {
        let rogue = RemoteProxy(origin: proxyOrigin) { _ in URL(string: "https://evil.test/x.png")! }!
        let rendered = MailRenderer.render(.html(html), options: RenderOptions(allowRemote: true, proxy: rogue))
        #expect(!rendered.remoteContentLoaded)
        #expect(rendered.hasBlockedContent)
        #expect(!rendered.html.contains("evil.test"))
        #expect(!rendered.html.contains(#" src="https"#))
    }

    @Test func proxyRequiresPlainHTTPOrigin() {
        #expect(RemoteProxy(origin: URL(string: "ftp://x.test")!) { $0 } == nil)
        #expect(RemoteProxy(origin: URL(string: "https://x.test%3Bscript-src.test")!) { $0 } == nil)
        #expect(RemoteProxy(origin: URL(string: "https://x.test:8443")!) { $0 }?.origin == "https://x.test:8443")
    }

    // AC3
    @Test func trackingPixelsAreCounted() {
        let html = """
            <img src="https://t.example.org/o.gif" width="1" height="1">\
            <img src="https://t.example.org/b.png" style="width: 1px; height: 1px">\
            <img src="https://t.example.org/c.png" width="2">\
            <img src="https://t.example.org/d.png" style="display:none">\
            <img src="https://t.example.org/wf/open?upn=abc">\
            <img src="https://t.example.org/hero.png" width="600" height="200">\
            <img src="https://t.example.org/spacer.png" width="1" height="40">
            """
        let rendered = MailRenderer.render(.html(html))
        #expect(rendered.trackingPixelCount == 5)
        #expect(rendered.remoteResources.filter(\.isTrackingPixel).count == 5)
        #expect(rendered.remoteResources.count == 7)
        #expect(bodyContent(rendered).components(separatedBy: #"data-tm-tracking="1""#).count == 6)
    }

    @Test func trackingPixelsAreCountedWhenLoadingToo() {
        let rendered = MailRenderer.render(
            .html(#"<img src="https://t.example.org/p.gif" width="1" height="1">"#),
            options: RenderOptions(allowRemote: true, proxy: makeProxy()))
        #expect(rendered.trackingPixelCount == 1)
        #expect(rendered.remoteContentLoaded)
    }

    @Test func plainMailHasNoRemoteResources() {
        let rendered = MailRenderer.render(.html("<p>Just text</p>"))
        #expect(rendered.remoteResources.isEmpty)
        #expect(rendered.trackingPixelCount == 0)
        #expect(!rendered.hasRemoteContent)
        #expect(!rendered.remoteContentLoaded)
    }

    @Test func nonWebSchemesInRemoteAttributesAreDropped() {
        let rendered = MailRenderer.render(.html(#"<img src="ftp://x.test/a.png"><img src="//cdn.example.org/a.png"><table background="javascript:alert(1)"><tr><td>x</td></tr></table>"#))
        #expect(rendered.remoteResources.isEmpty)
        let body = bodyContent(rendered).lowercased()
        #expect(!body.contains("ftp:"))
        #expect(!body.contains("cdn.example.org"))
        #expect(!body.contains("background="))
    }

    @Test func contentIDImagesResolveToLocalURLs() {
        let local = URL(string: "tmblob://e1/logo")!
        let options = RenderOptions(inlineImages: ["logo@mail": local])
        let rendered = MailRenderer.render(.html(#"<img src="cid:logo@mail"><img src="cid:logo%40mail"><img src="cid:missing@mail">"#), options: options)
        let body = bodyContent(rendered)
        #expect(body.components(separatedBy: #"src="tmblob://e1/logo""#).count == 3)
        #expect(!body.contains("missing@mail"))
        #expect(rendered.remoteResources.isEmpty)
        #expect(rendered.contentSecurityPolicy.contains("img-src data: cid: tmblob:;"))
    }

    @Test func contentIDMapNormalizesAngleBrackets() {
        let options = RenderOptions(inlineImages: ["<logo@mail>": URL(string: "tmblob://e1/logo")!])
        let rendered = MailRenderer.render(.html(#"<img src="cid:logo@mail">"#), options: options)
        #expect(bodyContent(rendered).contains(#"src="tmblob://e1/logo""#))
    }

    @Test func contentIDMapCannotSmuggleRemoteOrScriptURLs() {
        let options = RenderOptions(inlineImages: [
            "a": URL(string: "https://evil.test/a.png")!, "b": URL(string: "javascript:alert(1)")!,
        ])
        let rendered = MailRenderer.render(.html(#"<img src="cid:a"><img src="cid:b">"#), options: options)
        let body = bodyContent(rendered).lowercased()
        #expect(!body.contains("evil.test"))
        #expect(!body.contains("javascript:"))
    }
}
