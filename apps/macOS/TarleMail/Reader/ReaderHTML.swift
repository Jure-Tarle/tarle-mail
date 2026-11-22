import Foundation
import TMMailContent

/// Prepares the sanitized HTML of `TMMailContent` for the web view.
///
/// The renderer points remote images at the server's proxy (`https://<server>/api/v1/remote-images?url=…`). A
/// `WKWebView` cannot hand an `https` request to the app, and the proxy needs the account's key, which the page must
/// never see. So the proxy URLs become `tmimg://i/?url=…`, the app answers those through `ReaderModel.loadProxiedImage`,
/// and the page's content security policy allows that scheme instead of the server's origin.
enum ReaderHTML {
    static let imageScheme = "tmimg"
    static let baseURL = URL(string: "\(imageScheme)://mail/")!

    private static let policyTagStart = #"<meta http-equiv="Content-Security-Policy" content=""#

    static func prepare(_ rendered: RenderedMail, server: URL) -> String {
        guard let origin = origin(of: server) else { return rendered.html }
        var html = rendered.html.replacingOccurrences(
            of: origin + proxyPath + "?", with: "\(imageScheme)://i/?", options: .caseInsensitive)
        let policy = rendered.contentSecurityPolicy.replacingOccurrences(of: origin, with: "\(imageScheme):", options: .caseInsensitive)
        if let start = html.range(of: policyTagStart), let end = html[start.upperBound...].firstIndex(of: "\"") {
            html.replaceSubrange(start.upperBound..<end, with: escapeAttribute(policy))
        }
        if let head = html.range(of: "</head>") {
            html.insert(contentsOf: "<style>\(style)</style>", at: head.lowerBound)
        }
        return html
    }

    /// The proxy URL behind a `tmimg://i/?url=…` request, or nil for anything else.
    static func proxyURL(forImageRequest request: URL, server: URL) -> URL? {
        guard request.scheme == imageScheme, request.host() == "i", let query = request.query(percentEncoded: true),
            !query.isEmpty, let origin = origin(of: server)
        else { return nil }
        return URL(string: origin + proxyPath + "?" + query)
    }

    private static let proxyPath = "/api/v1/remote-images"

    private static let style = """
        html{color-scheme:light}
        body{margin:0;padding:4px 0 12px;font:14px/1.45 -apple-system,system-ui,sans-serif;overflow-wrap:anywhere}
        img{max-width:100%;height:auto}
        """

    private static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased() else { return nil }
        return scheme + "://" + host + (url.port.map { ":\($0)" } ?? "")
    }

    private static func escapeAttribute(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}
