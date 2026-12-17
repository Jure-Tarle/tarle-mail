import AppKit
import Foundation
import Testing
import TMFeatures
import WebKit
@testable import TarleMail

/// The real `WKWebView` of the reader in the app process: no script, no network, no navigation (plans/01 M3.3 AC 1 and 3).
@MainActor
@Suite("Mail web view")
struct MailWebViewTests {
    private func controller() async throws -> (MailWebController, ReaderModel) {
        let (_, session) = try await signedInApp()
        let reader = ReaderModel(session: session, imageScheme: ReaderModel.imageScheme)
        let controller = MailWebController(reader: reader)
        controller.webView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        return (controller, reader)
    }

    private func page(_ body: String) -> String {
        "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body>\(body)</body></html>"
    }

    private func text(_ controller: MailWebController, id: String) async -> String? {
        try? await controller.webView.evaluateJavaScript("document.getElementById('\(id)').textContent") as? String
    }

    @Test func scriptsInThePageDoNotRun() async throws {
        let (controller, _) = try await controller()
        controller.show(page("<p id=\"t\">before</p><script>document.getElementById('t').textContent='after'</script>"))
        await controller.loaded()
        #expect(await text(controller, id: "t") == "before")
    }

    @Test func theWebViewTakesTheHeightOfItsContent() async throws {
        let (controller, _) = try await controller()
        controller.show(page("<div style=\"height:900px\">tall</div>"))
        await controller.loaded()
        let measured = await eventually { controller.height >= 900 }
        #expect(measured, "height \(controller.height)")
    }

    @Test func linkClicksNavigateNowhereAndOnlyWebLinksLeaveTheApp() async throws {
        let (controller, _) = try await controller()
        var opened: [URL] = []
        var targets: [String?] = []
        controller.openExternal = { opened.append($0) }
        controller.onLinkTarget = { targets.append($0) }
        controller.show(page("<a id=\"web\" href=\"https://example.com/offer\">offer</a><a id=\"js\" href=\"javascript:alert(1)\">js</a><a id=\"file\" href=\"file:///etc/passwd\">file</a>"))
        await controller.loaded()
        let before = controller.webView.url

        _ = try? await controller.webView.evaluateJavaScript("document.getElementById('js').click()")
        _ = try? await controller.webView.evaluateJavaScript("document.getElementById('file').click()")
        try await Task.sleep(for: .milliseconds(300))
        #expect(opened.isEmpty)

        _ = try? await controller.webView.evaluateJavaScript("document.getElementById('web').click()")
        let followed = await eventually { opened.count == 1 }
        #expect(followed)
        #expect(opened == [URL(string: "https://example.com/offer")!])
        #expect(targets == ["https://example.com/offer"])
        #expect(controller.webView.url == before)
    }

    @Test func remoteImagesOfThePageAreNeverRequested() async throws {
        let counter = RequestCounter()
        let rules = try #require(await MailContentRules.list())
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(rules)
        // A scheme the page may not use stands in for the network: if the rules let it through, the handler counts it.
        configuration.setURLSchemeHandler(counter, forURLScheme: "evilimg")
        configuration.setURLSchemeHandler(counter, forURLScheme: ReaderHTML.imageScheme)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: configuration)
        let delegate = LoadDelegate()
        webView.navigationDelegate = delegate
        webView.loadHTMLString(
            page("<img id=\"a\" src=\"evilimg://x/a.png\"><img id=\"b\" src=\"tmimg://i/?url=x\"><link rel=\"stylesheet\" href=\"evilimg://x/s.css\">"),
            baseURL: ReaderHTML.baseURL)
        await delegate.finished()
        try await Task.sleep(for: .milliseconds(500))
        #expect(counter.requested.contains { $0.hasPrefix("tmimg://") })
        #expect(!counter.requested.contains { $0.hasPrefix("evilimg://") }, "\(counter.requested)")
    }

    @Test func proxiedImagesLoadThroughTheSchemeHandler() async throws {
        let (controller, reader) = try await controller()
        let remote = "https://images.example.net/hero.png"
        let encoded = remote.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? remote
        controller.show(page("<img id=\"i\" src=\"tmimg://i/?url=\(encoded)\">"))
        await controller.loaded()
        let width = await eventually {
            ((try? await controller.webView.evaluateJavaScript("document.getElementById('i').naturalWidth") as? NSNumber)?.intValue ?? 0) == 1
        }
        #expect(width)
        _ = reader
    }
}

@MainActor
private final class RequestCounter: NSObject, WKURLSchemeHandler {
    private(set) var requested: [String] = []

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        requested.append(urlSchemeTask.request.url?.absoluteString ?? "")
        urlSchemeTask.didFailWithError(URLError(.cancelled))
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

@MainActor
private final class LoadDelegate: NSObject, WKNavigationDelegate {
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func finished() async {
        await withCheckedContinuation { waiters.append($0) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }
}
