import Foundation
import TMFeatures
import WebKit

/// Serves the `tmimg://` images of the mail web view: `tmimg://i/?url=…` for remote images and `tmimg://c/<n>` for inline
/// parts. `ReaderModel.loadProxiedImage(url:)` checks the request, loads it with the account's key through the
/// server's proxy (or reads the downloaded part), and the web view gets the image bytes. The web view never sees the
/// key, and a request that is neither fails.
@MainActor
final class ProxiedImageSchemeHandler: NSObject, WKURLSchemeHandler {
    private let reader: ReaderModel
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(reader: ReaderModel) {
        self.reader = reader
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let requested = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let key = ObjectIdentifier(urlSchemeTask)
        tasks[key] = Task { [reader] in
            defer { tasks[key] = nil }
            do {
                let (data, mimeType) = try await reader.loadProxiedImage(url: requested)
                guard !Task.isCancelled else { return }
                urlSchemeTask.didReceive(
                    URLResponse(url: requested, mimeType: mimeType, expectedContentLength: data.count, textEncodingName: nil))
                urlSchemeTask.didReceive(data)
                urlSchemeTask.didFinish()
            } catch {
                guard !Task.isCancelled else { return }
                urlSchemeTask.didFailWithError(error)
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask)
        tasks[key]?.cancel()
        tasks[key] = nil
    }
}
