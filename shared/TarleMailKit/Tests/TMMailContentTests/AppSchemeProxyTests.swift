import Foundation
import Testing

@testable import TMMailContent

struct AppSchemeProxyTests {
    private let html = #"<p>Hi</p><img src="https://cdn.example.org/a.png?x=1&y=2"><img src="cid:logo@example"><table background="https://cdn.example.org/bg.png"><tr><td>x</td></tr></table>"#

    @Test func approvedImagesBecomeAppSchemeURLs() throws {
        let proxy = try #require(RemoteProxy(scheme: "tmimg"))
        let rendered = MailRenderer.render(.html(html), options: RenderOptions(allowRemote: true, proxy: proxy))
        let body = bodyContent(rendered)
        #expect(rendered.remoteContentLoaded)
        #expect(body.contains(#"src="tmimg://i/?url=https%3A%2F%2Fcdn.example.org%2Fa.png%3Fx%3D1%26y%3D2""#))
        #expect(body.contains(#"background="tmimg://i/?url=https%3A%2F%2Fcdn.example.org%2Fbg.png""#))
        #expect(!body.contains("https://cdn.example.org"))
        #expect(rendered.contentSecurityPolicy.contains("img-src data: cid: tmimg:;"))
        #expect(rendered.html.contains("img-src data: cid: tmimg:;"))
    }

    @Test func blockedImagesDoNotOpenTheScheme() throws {
        let proxy = try #require(RemoteProxy(scheme: "tmimg"))
        let rendered = MailRenderer.render(.html(html), options: RenderOptions(allowRemote: false, proxy: proxy))
        #expect(!rendered.remoteContentLoaded)
        #expect(!rendered.contentSecurityPolicy.contains("tmimg"))
        #expect(!bodyContent(rendered).contains("tmimg://"))
    }

    @Test func inlineImagesKeepTheSchemeOnceInThePolicy() throws {
        let proxy = try #require(RemoteProxy(scheme: "tmimg"))
        let options = RenderOptions(
            allowRemote: true, proxy: proxy, inlineImages: ["logo@example": URL(string: "tmimg://c/0")!])
        let rendered = MailRenderer.render(.html(html), options: options)
        #expect(bodyContent(rendered).contains(#"src="tmimg://c/0""#))
        #expect(rendered.contentSecurityPolicy.contains("img-src data: cid: tmimg:;"))
        #expect(rendered.contentSecurityPolicy.components(separatedBy: "tmimg:").count == 2)
    }

    @Test func inlineImagesWorkWithoutAProxy() {
        let options = RenderOptions(inlineImages: ["logo@example": URL(string: "tmimg://c/0")!])
        let rendered = MailRenderer.render(.html(html), options: options)
        #expect(bodyContent(rendered).contains(#"src="tmimg://c/0""#))
        #expect(rendered.contentSecurityPolicy.contains("img-src data: cid: tmimg:;"))
    }

    @Test func schemesTheWebOwnsAreRefused() {
        for scheme in ["http", "https", "javascript", "data", "file", "cid", "1abc", "a b", "", "TMIMG:"] {
            #expect(RemoteProxy(scheme: scheme) == nil, "\(scheme)")
        }
        #expect(RemoteProxy(scheme: "TMImg")?.origin == "tmimg:")
    }

    @Test func requestsMapBackToTheRemoteURLAndNothingElse() {
        func remote(_ request: String, scheme: String = "tmimg") -> String? {
            URL(string: request).flatMap { RemoteProxy.remoteURL(inRequest: $0, scheme: scheme) }?.absoluteString
        }
        #expect(remote("tmimg://i/?url=https%3A%2F%2Fcdn.example.org%2Fa.png%3Fx%3D1%26y%3D2") == "https://cdn.example.org/a.png?x=1&y=2")
        #expect(remote("tmimg://other/?url=https%3A%2F%2Fcdn.example.org%2Fa.png") == nil)
        #expect(remote("tmimg://i/") == nil)
        #expect(remote("tmimg://i/?url=javascript%3Aalert(1)") == nil)
        #expect(remote("tmimg://i/?url=file%3A%2F%2F%2Fetc%2Fpasswd") == nil)
        #expect(remote("https://i/?url=https%3A%2F%2Fcdn.example.org%2Fa.png") == nil)
        #expect(remote("tmimg://i/?url=https%3A%2F%2Fcdn.example.org%2Fa.png", scheme: "other") == nil)
    }
}
