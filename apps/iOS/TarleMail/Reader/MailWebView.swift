import SwiftUI
import TMFeatures
import TMMailContent
import WebKit

/// Shows one rendered message. The protections stack (plans/01 M3.3, plans/02 I3.3):
/// - JavaScript is off for the page;
/// - the CSP of `TMMailContent` is embedded, with the image origin swapped for the app's own scheme;
/// - a content rule list blocks every http(s), ftp and websocket request;
/// - remote images load only through `ProxiedImageSchemeHandler`, which adds the key in the app, never in the web view;
/// - every navigation is cancelled, and a tapped link goes to `LinkPolicy` and then to the user's confirmation.
struct MailWebView: UIViewRepresentable {
    let rendered: RenderedMail
    let reader: ReaderModel
    /// The account's server; the proxy for remote images lives there.
    let serverURL: URL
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
            ProxiedImageSchemeHandler(reader: reader, serverURL: serverURL), forURLScheme: ProxiedImageSchemeHandler.scheme)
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

    // MARK: Document

    /// The renderer's HTML with its proxy URLs and CSP origin pointed at the app's scheme, and light/dark support.
    static func document(for rendered: RenderedMail, serverURL: URL) -> String {
        let proxyPath = serverURL.appending(path: "api/v1/remote-images").absoluteString
        let schemeProxy = "\(ProxiedImageSchemeHandler.scheme)://proxy/api/v1/remote-images"
        var html = rendered.html.replacingOccurrences(of: proxyPath, with: schemeProxy, options: .caseInsensitive)
        var origin = URLComponents()
        origin.scheme = serverURL.scheme
        origin.host = serverURL.host()
        origin.port = serverURL.port
        if let originText = origin.string {
            let policy = rendered.contentSecurityPolicy.replacingOccurrences(
                of: originText, with: "\(ProxiedImageSchemeHandler.scheme):", options: .caseInsensitive)
            if let range = html.range(of: #"<meta http-equiv="Content-Security-Policy" content="[^"]*">"#, options: .regularExpression) {
                html.replaceSubrange(range, with: #"<meta http-equiv="Content-Security-Policy" content="\#(policy)">"#)
            }
        }
        let style = """
            <style>:root{color-scheme:light dark}\
            body{font:-apple-system-body;margin:0;overflow-wrap:anywhere}\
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
            let document = MailWebView.document(for: rendered, serverURL: parent.serverURL)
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
