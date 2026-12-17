import TMMailContent
import Testing
import UIKit
import WebKit
@testable import TarleMail

/// A support mail from Apple showed its lines on top of each other on an iPhone (seen on a real device, 03.12.2026).
/// The message is laid out wider than the phone and sets its line height in pixels; iOS text autosizing then enlarged
/// the font but not the line height. The reader shrinks wide messages itself (``MailWebView/fitScript``), so the
/// text keeps the size the message gives it.
@MainActor
@Suite("Mail web view keeps the message's text size")
struct MailWebViewTextSizeTests {
    private final class Loaded: NSObject, WKNavigationDelegate {
        var continuation: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            continuation?.resume()
            continuation = nil
        }
    }

    private func load(_ body: String) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        MailWebView.installFit(in: configuration.userContentController)
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), configuration: configuration)
        let window = UIWindow(frame: webView.frame)
        window.addSubview(webView)
        window.isHidden = false
        let delegate = Loaded()
        webView.navigationDelegate = delegate
        let rendered = MailRenderer.render(.html(body))
        await withCheckedContinuation { continuation in
            delegate.continuation = continuation
            webView.loadHTMLString(MailWebView.document(for: rendered), baseURL: nil)
        }
        try await Task.sleep(for: .milliseconds(400))
        return webView
    }

    /// The height of one glyph box in the probe line, against the line height the message sets.
    private func glyphHeight(_ webView: WKWebView) async throws -> Double {
        let value = try await webView.evaluateJavaScript(
            "(() => { const r = document.createRange(); r.selectNodeContents(document.querySelector('td p'));"
                + " const z = parseFloat(document.body.style.zoom || '1');"
                + " return r.getClientRects()[0].height / z; })()",
            in: nil, contentWorld: .defaultClient)
        return (value as? NSNumber)?.doubleValue ?? .infinity
    }

    @Test func aWideMessageWithPixelLineHeightsKeepsItsFontSize() async throws {
        let paragraph = String(repeating: "Vielen Dank, dass Sie sich an den Entwickler-Support gewandt haben. ", count: 12)
        let webView = try await load(
            "<table width=\"700\" style=\"width:700px\"><tr><td style=\"font-size:14px;line-height:18px\">"
                + "<p>Guten Tag,</p><p>\(paragraph)</p><p>\(paragraph)</p></td></tr></table>")
        let height = try await glyphHeight(webView)
        // 14 px text has a glyph box of about 17 px; enlarged text overflows the 18 px line.
        #expect(height <= 18.5, "glyph box \(height) px is taller than the 18 px line")
    }
}
