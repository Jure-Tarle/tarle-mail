import AppKit
import OSLog
import SwiftUI
import TMFeatures
import TMMailContent
import WebKit

/// SwiftUI wrapper of ``MailWebController``.
struct MailWebView: NSViewRepresentable {
    let html: String
    let reader: ReaderModel
    @Binding var height: CGFloat
    @Binding var linkTarget: String?
    let onCompose: (MailtoComponents) -> Void

    func makeCoordinator() -> MailWebController {
        MailWebController(reader: reader)
    }

    func makeNSView(context: Context) -> MailWKWebView {
        context.coordinator.webView
    }

    func updateNSView(_ view: MailWKWebView, context: Context) {
        let controller = context.coordinator
        controller.onHeight = { height = $0 }
        controller.onLinkTarget = { linkTarget = $0 }
        controller.onCompose = onCompose
        controller.show(html)
    }
}

/// Shows one rendered message (plans/01 M3.3, plans/03 S9). The page cannot run scripts, load anything from the
/// network, or navigate: JavaScript is off for the page, a content rule list blocks every subresource except the
/// app's own image scheme and `data:`, every navigation is cancelled and decided by `ReaderModel.decide(link:)`, and
/// the page sits in a non-persistent data store. The web view has the height of its content, so the message scrolls
/// with the reader and not inside it.
@MainActor
final class MailWebController: NSObject, WKNavigationDelegate, WKUIDelegate {
    let webView: MailWKWebView
    private let reader: ReaderModel
    private let images: ImageSchemeHandler
    private var rulesReady = false
    private var pendingHTML: String?
    private var shownHTML: String?
    private var pendingMainLoads = 0
    private var loadWaiters: [CheckedContinuation<Void, Never>] = []

    var onHeight: ((CGFloat) -> Void)?
    var onLinkTarget: ((String?) -> Void)?
    var onCompose: ((MailtoComponents) -> Void)?
    /// Opens a link in the default browser; replaced in tests.
    var openExternal: (URL) -> Void = { NSWorkspace.shared.open($0) }
    private(set) var height: CGFloat = 0

    init(reader: ReaderModel) {
        self.reader = reader
        images = ImageSchemeHandler(reader: reader)
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(images, forURLScheme: ReaderHTML.imageScheme)
        webView = MailWKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.setAccessibilityIdentifier("reader.web")
        webView.onHover = { [weak self] target in self?.onLinkTarget?(target) }
        webView.onWidthChange = { [weak self] in self?.measure() }
        // The page loads only once the rule list is in place; without it nothing is shown.
        Task {
            guard let rules = await MailContentRules.list() else { return }
            webView.configuration.userContentController.add(rules)
            rulesReady = true
            if let html = pendingHTML { load(html) }
        }
    }

    func show(_ html: String) {
        guard html != shownHTML else { return }
        shownHTML = html
        if rulesReady { load(html) } else { pendingHTML = html }
    }

    /// Returns when the page that `show` started has finished loading (or failed to).
    func loaded() async {
        await withCheckedContinuation { loadWaiters.append($0) }
    }

    private func load(_ html: String) {
        pendingHTML = nil
        pendingMainLoads += 1
        webView.loadHTMLString(html, baseURL: ReaderHTML.baseURL)
    }

    private func finishLoad() {
        let waiters = loadWaiters
        loadWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    // MARK: Height

    /// JavaScript of the page is off; the app's own `evaluateJavaScript` still runs.
    func measure() {
        Task {
            guard let value = try? await webView.evaluateJavaScript("document.documentElement.offsetHeight") as? NSNumber
            else { return }
            let measured = ceil(value.doubleValue)
            if measured > 0, abs(measured - height) > 0.5 {
                height = measured
                onHeight?(measured)
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        measure()
        finishLoad()
        // Images that arrive after the first layout change the height.
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            measure()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finishLoad()
    }

    // MARK: Navigation

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, preferences: WKWebpagePreferences
    ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        preferences.allowsContentJavaScript = false
        // Our own `loadHTMLString` is the only navigation that goes through.
        if pendingMainLoads > 0, navigationAction.navigationType == .other, navigationAction.targetFrame?.isMainFrame == true {
            pendingMainLoads -= 1
            return (.allow, preferences)
        }
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
            follow(url)
        }
        return (.cancel, preferences)
    }

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }

    /// The target is shown first, then handed to the system browser; everything else the policy refuses does nothing.
    private func follow(_ url: URL) {
        switch reader.decide(link: url) {
        case .openExternal(let target):
            onLinkTarget?(target.absoluteString)
            openExternal(target)
        case .compose(let components):
            onCompose?(components)
        case .confirmCall, .block:
            break
        }
    }
}

/// Answers `tmimg://` requests through the image proxy of the account; the page never holds the key.
@MainActor
final class ImageSchemeHandler: NSObject, WKURLSchemeHandler {
    private let reader: ReaderModel
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(reader: ReaderModel) {
        self.reader = reader
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask as AnyObject)
        let server = reader.session.services.api.baseURL
        guard let requested = urlSchemeTask.request.url, let proxied = ReaderHTML.proxyURL(forImageRequest: requested, server: server)
        else {
            urlSchemeTask.didFailWithError(URLError(.unsupportedURL))
            return
        }
        tasks[key] = Task {
            defer { tasks[key] = nil }
            do {
                let (data, mimeType) = try await reader.loadProxiedImage(url: proxied)
                guard !Task.isCancelled else { return }
                urlSchemeTask.didReceive(
                    URLResponse(url: requested, mimeType: mimeType, expectedContentLength: data.count, textEncodingName: nil))
                urlSchemeTask.didReceive(data)
                urlSchemeTask.didFinish()
            } catch {
                guard !Task.isCancelled else { return }
                urlSchemeTask.didFailWithError(URLError(.cannotLoadFromNetwork))
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask as AnyObject)
        tasks[key]?.cancel()
        tasks[key] = nil
    }
}

/// Blocks every load the page could start, except images from the app's scheme and from `data:`. The main document
/// is not in the list: it comes from `loadHTMLString`, and the navigation delegate decides about it.
@MainActor
enum MailContentRules {
    private static let logger = Logger(subsystem: "TarleMail", category: "reader")
    private static var compiled: WKContentRuleList?

    private static let rules = """
        [
          {"trigger":{"url-filter":".*","resource-type":["image","style-sheet","script","font","raw","svg-document","media","popup","ping","fetch","other"]},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^\(ReaderHTML.imageScheme):","resource-type":["image"]},"action":{"type":"ignore-previous-rules"}},
          {"trigger":{"url-filter":"^data:","resource-type":["image"]},"action":{"type":"ignore-previous-rules"}}
        ]
        """

    static func list() async -> WKContentRuleList? {
        if let compiled { return compiled }
        do {
            let list = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "tarle-mail-block-v1", encodedContentRuleList: rules)
            compiled = list
            return list
        } catch {
            logger.error("content rules failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}

/// A web view that never scrolls on its own, reports the link under the pointer, and offers only copy and look up in
/// its context menu.
final class MailWKWebView: WKWebView {
    var onHover: ((String?) -> Void)?
    var onWidthChange: (() -> Void)?
    private var probing = false

    private static let allowedMenuItems: Set<String> = [
        "WKMenuItemIdentifierCopy", "WKMenuItemIdentifierCopyLink", "WKMenuItemIdentifierCopyImage",
        "WKMenuItemIdentifierLookUp", "WKMenuItemIdentifierShareMenu", "WKMenuItemIdentifierSpeech",
    ]

    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged { onWidthChange?() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard !probing else { return }
        probing = true
        let point = convert(event.locationInWindow, from: nil)
        let script = """
            (function(x,y){var e=document.elementFromPoint(x,y);var a=e&&e.closest?e.closest('a[href]'):null;return a?a.href:null})(\(Int(point.x)),\(Int(point.y)))
            """
        Task { @MainActor in
            let target = try? await evaluateJavaScript(script) as? String
            onHover?(target)
            try? await Task.sleep(for: .milliseconds(60))
            probing = false
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(nil)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        menu.items.removeAll { !Self.allowedMenuItems.contains($0.identifier?.rawValue ?? "") }
    }
}
