import Foundation
import TMFeatures
import WebKit

/// Serves `tmproxy://proxy/api/v1/remote-images?url=…` to the mail web view. The request becomes the server's proxy
/// URL, `ReaderModel.loadProxiedImage(url:)` loads it with the account's key, and the web view gets the image bytes.
/// The web view never sees the key, and a request that is not a proxy URL fails.
@MainActor
final class ProxiedImageSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "tmproxy"

    private let reader: ReaderModel
    private let serverURL: URL
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(reader: ReaderModel, serverURL: URL) {
        self.reader = reader
        self.serverURL = serverURL
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let requested = urlSchemeTask.request.url, let proxied = proxyURL(for: requested) else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let key = ObjectIdentifier(urlSchemeTask)
        tasks[key] = Task { [reader] in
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
                urlSchemeTask.didFailWithError(error)
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask)
        tasks[key]?.cancel()
        tasks[key] = nil
    }

    /// `tmproxy://proxy/api/v1/remote-images?url=…` as the proxy URL on the account's server; nil for anything else.
    private func proxyURL(for url: URL) -> URL? {
        guard url.scheme == Self.scheme, url.path == "/api/v1/remote-images",
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let server = URLComponents(url: serverURL, resolvingAgainstBaseURL: false)
        else { return nil }
        components.scheme = server.scheme
        components.host = server.host
        components.port = server.port
        return components.url
    }
}
