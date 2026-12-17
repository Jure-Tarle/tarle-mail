import Foundation
import TMFeatures
import TMMailContent

/// Prepares the sanitized HTML of `TMMailContent` for the web view.
///
/// A `WKWebView` cannot hand an `https` request to the app, and the image proxy needs the account's key, which the
/// page must never see. `ReaderModel` is created with the `tmimg` scheme, so the renderer already writes proxied images
/// as `tmimg://i/?url=…` and inline images as `tmimg://c/<n>`, and allows that scheme in the page's content security
/// policy. The app answers those requests through `ReaderModel.loadProxiedImage`.
enum ReaderHTML {
    static let imageScheme = ReaderModel.imageScheme
    static let baseURL = URL(string: "\(imageScheme)://mail/")!

    static func prepare(_ rendered: RenderedMail) -> String {
        guard let head = rendered.html.range(of: "</head>") else { return rendered.html }
        var html = rendered.html
        html.insert(contentsOf: "<style>\(style)</style>", at: head.lowerBound)
        return html
    }

    private static let style = """
        html{color-scheme:light}
        body{margin:0;padding:4px 0 12px;font:14px/1.45 -apple-system,system-ui,sans-serif;overflow-wrap:anywhere}
        img{max-width:100%;height:auto}
        """
}
