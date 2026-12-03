import SwiftUI
import TMFeatures
import TMMailContent
import WebKit

/// Shows one rendered message. The protections stack (plans/01 M3.3, plans/02 I3.3):
/// - JavaScript is off for the page;
/// - the CSP of `TMMailContent` is embedded; `ReaderModel` renders images for the app's own scheme;
/// - a content rule list blocks every http(s), ftp and websocket request;
/// - remote images load only through `ProxiedImageSchemeHandler`, which adds the key in the app, never in the web view;
/// - every navigation is cancelled, and a tapped link goes to `LinkPolicy` and then to the user's confirmation.
struct MailWebView: UIViewRepresentable {
    let rendered: RenderedMail
    let reader: ReaderModel
    @Binding var height: CGFloat
    let onLink: (LinkDecision) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.dataDetectorTypes = []
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.setURLSchemeHandler(
            ProxiedImageSchemeHandler(reader: reader), forURLScheme: ReaderModel.imageScheme)
        Self.installFit(in: configuration.userContentController)
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.backgroundColor = .clear
        webView.allowsLinkPreview = false
        webView.navigationDelegate = context.coordinator
        context.coordinator.observeHeight(of: webView)
        webView.accessibilityIdentifier = "reader-web-view"
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.load(rendered, in: webView)
    }

    // MARK: Fitting wide messages

    /// Newsletters are often laid out for a fixed width (600–700 pt tables, wide banners). The reader does not scroll
    /// sideways, so such a message is shrunk with CSS zoom to the width it has, like Apple Mail and the web app; it is
    /// fitted again when images arrive or the width changes. The script runs in the app's own content world: page
    /// JavaScript stays off, and the message cannot see or change it.
    static let fitScript = """
        (() => {
          let fittedWidth = -1;
          const fit = () => {
            const body = document.body;
            if (!body) return;
            const available = document.documentElement.clientWidth;
            body.style.zoom = "";
            const natural = Math.max(body.scrollWidth, document.documentElement.scrollWidth);
            fittedWidth = available;
            if (available > 0 && natural > available + 1) body.style.zoom = String(available / natural);
          };
          fit();
          document.addEventListener("load", fit, true);
          new ResizeObserver(() => { if (document.documentElement.clientWidth !== fittedWidth) fit(); })
            .observe(document.documentElement);
        })();
        """

    /// Adds ``fitScript`` to a web view's configuration.
    static func installFit(in controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(
            source: fitScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
    }

    // MARK: Document

    /// The renderer's HTML (its images already point at the app's scheme) on a light page. Mail HTML is written for a
    /// white page and sets its own backgrounds without text colours (or the reverse), so in dark mode it would show
    /// white text on white tables; like the web app and the Mac app, the reader shows every message light.
    /// Text autosizing is off: for a message wider than the phone, iOS enlarged the font but not a line height set in
    /// pixels, so lines overlapped. ``fitScript`` shrinks wide messages as a whole instead.
    static func document(for rendered: RenderedMail) -> String {
        var html = rendered.html
        let style = """
            <style>:root{color-scheme:light;background:#fff;-webkit-text-size-adjust:100%;text-size-adjust:100%}\
            body{font:-apple-system-body;margin:0;padding:12px;overflow-wrap:anywhere;color:#202124;background:#fff}\
            img{max-width:100%;height:auto}</style>
            """
        if let range = html.range(of: "</head>") {
            html.replaceSubrange(range, with: style + "</head>")
        }
        return html
    }

    // MARK: Coordinator

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: MailWebView
        private var loadedDocument: String?
        private var hasRuleList = false
        private var heightObservation: NSKeyValueObservation?

        init(_ parent: MailWebView) {
            self.parent = parent
        }

        func observeHeight(of webView: WKWebView) {
            heightObservation = webView.scrollView.observe(\.contentSize, options: [.new]) { [weak self] _, change in
                guard let height = change.newValue?.height else { return }
                Task { @MainActor in self?.report(height) }
            }
        }

        private func report(_ contentHeight: CGFloat) {
            let height = ceil(contentHeight)
            if abs(parent.height - height) > 1 { parent.height = height }
        }

        func load(_ rendered: RenderedMail, in webView: WKWebView) {
            let document = MailWebView.document(for: rendered)
            guard document != loadedDocument else { return }
            loadedDocument = document
            Task {
                // Without the rule list nothing is loaded: the protection fails closed.
                if !hasRuleList {
                    guard let list = await ContentRuleLists.blockExternal() else { return }
                    webView.configuration.userContentController.add(list)
                    hasRuleList = true
                }
                guard document == loadedDocument else { return }
                webView.loadHTMLString(document, baseURL: nil)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            let url = navigationAction.request.url
            // The one allowed navigation is our own loadHTMLString (about:blank) in the main frame.
            if navigationAction.navigationType == .other, navigationAction.targetFrame?.isMainFrame == true,
                url == nil || url?.scheme == "about"
            {
                return .allow
            }
            if navigationAction.navigationType == .linkActivated, let url {
                parent.onLink(parent.reader.decide(link: url))
            }
            return .cancel
        }
    }
}

/// The rule list that blocks everything external, compiled once per process.
@MainActor
private enum ContentRuleLists {
    private static var compiled: WKContentRuleList?

    static func blockExternal() async -> WKContentRuleList? {
        if let compiled { return compiled }
        // WebKit's url-filter has no alternation, so one rule per scheme.
        let rules = ["^https?://", "^ftp://", "^wss?://"]
            .map { #"{"trigger":{"url-filter":"\#($0)"},"action":{"type":"block"}}"# }
            .joined(separator: ",")
        let encoded = "[\(rules)]"
        compiled = try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "TarleMailBlockExternal", encodedContentRuleList: encoded)
        return compiled
    }
}
