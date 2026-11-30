import Testing
import UIKit
import WebKit
@testable import TarleMail

/// Newsletters laid out for a fixed width (600–700 pt tables) were cut off on the iPhone, because the reader does not
/// scroll sideways (seen on a real device, 30.11.2026). Like Apple Mail and the web app, the reader shrinks such a
/// message to the width it has; page JavaScript stays off.
@MainActor
@Suite("Mail web view fits wide messages")
struct MailWebViewFitTests {
    private final class Loaded: NSObject, WKNavigationDelegate {
        var continuation: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            continuation?.resume()
            continuation = nil
        }
    }

    private func load(_ body: String, width: CGFloat) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        MailWebView.installFit(in: configuration.userContentController)
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: 800), configuration: configuration)
        let delegate = Loaded()
        webView.navigationDelegate = delegate
        let html = "<html><head><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"></head><body>\(body)</body></html>"
        await withCheckedContinuation { continuation in
            delegate.continuation = continuation
            webView.loadHTMLString(html, baseURL: nil)
        }
        // The fit runs at the end of the document; give layout a moment.
        try await Task.sleep(for: .milliseconds(300))
        return webView
    }

    private func overflow(_ webView: WKWebView) async throws -> Double {
        let value = try await webView.evaluateJavaScript(
            "document.documentElement.scrollWidth - document.documentElement.clientWidth", in: nil, contentWorld: .defaultClient)
        return (value as? NSNumber)?.doubleValue ?? .infinity
    }

    @Test func aFixedWidthNewsletterFitsTheWidthWithoutScrollingSideways() async throws {
        let webView = try await load(
            "<table width=\"700\" style=\"width:700px\"><tr><td>Apple Store Black Friday</td></tr></table>", width: 390)
        #expect(try await overflow(webView) <= 1)
    }

    @Test func aMessageThatFitsKeepsItsSize() async throws {
        let webView = try await load("<p>Hello Ada</p>", width: 390)
        let zoom = try await webView.evaluateJavaScript("document.body.style.zoom", in: nil, contentWorld: .defaultClient)
        #expect((zoom as? String ?? "").isEmpty)
        #expect(try await overflow(webView) <= 1)
    }
}
