import TMMailContent
import Testing
import UIKit
import WebKit
@testable import TarleMail

/// An ALDI newsletter showed almost only white on an iPhone in dark mode, and its colours appeared only in the
/// browser (seen on a real device, 02.12.2026). The reader declared `color-scheme: light dark`, so text without its
/// own colour turned white while the message kept its white table backgrounds. Mail HTML is written for a light
/// page; like the web app and the Mac app, the reader shows it light.
@MainActor
@Suite("Mail web view keeps mail light in dark mode")
struct MailWebViewColorSchemeTests {
    private final class Loaded: NSObject, WKNavigationDelegate {
        var continuation: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            continuation?.resume()
            continuation = nil
        }
    }

    private func loadInDarkMode(_ body: String) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), configuration: configuration)
        let window = UIWindow(frame: webView.frame)
        window.overrideUserInterfaceStyle = .dark
        window.addSubview(webView)
        window.isHidden = false
        let delegate = Loaded()
        webView.navigationDelegate = delegate
        let rendered = MailRenderer.render(.html(body))
        await withCheckedContinuation { continuation in
            delegate.continuation = continuation
            webView.loadHTMLString(MailWebView.document(for: rendered), baseURL: nil)
        }
        try await Task.sleep(for: .milliseconds(200))
        return webView
    }

    private func computed(_ property: String, of selector: String, in webView: WKWebView) async throws -> String {
        let value = try await webView.evaluateJavaScript(
            "getComputedStyle(document.querySelector('\(selector)')).\(property)", in: nil, contentWorld: .defaultClient)
        return value as? String ?? ""
    }

    @Test func textWithoutItsOwnColourStaysDarkOnAWhiteNewsletterTable() async throws {
        let webView = try await loadInDarkMode(
            "<table bgcolor=\"#ffffff\" width=\"600\"><tr><td><p>Angebote der Woche</p></td></tr></table>")
        #expect(try await computed("color", of: "p", in: webView) != "rgb(255, 255, 255)")
    }

    @Test func aMessageWithoutBackgroundGetsAWhitePageBehindItsDarkText() async throws {
        let webView = try await loadInDarkMode("<p>Hello Ada</p>")
        #expect(try await computed("backgroundColor", of: "body", in: webView) == "rgb(255, 255, 255)")
        #expect(try await computed("color", of: "p", in: webView) != "rgb(255, 255, 255)")
    }
}
