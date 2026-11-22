import Foundation

/// Builds `GET /api/v1/remote-images?url=<remote url>` (scope `jmap`): the server fetches the image so the sender
/// never sees the device. Loading the URL needs the bearer key, which the app's image loader adds.
public struct RemoteImageProxy: Sendable {
    public let baseURL: URL

    public init(baseURL: URL) {
        self.baseURL = baseURL
    }

    /// The proxy URL for an absolute http(s) image URL. The server refuses anything else with 400.
    public func proxiedURL(for remote: URL) -> URL {
        var components = URLComponents(
            url: ["api", "v1", "remote-images"].reduce(baseURL) { $0.appending(component: $1) }, resolvingAgainstBaseURL: false)
        components?.percentEncodedQuery = "url=" + Self.encode(remote.absoluteString)
        return components?.url ?? baseURL
    }

    /// For `TMMailContent.RemoteProxy(origin:rewrite:)`.
    public var rewrite: @Sendable (URL) -> URL {
        { proxiedURL(for: $0) }
    }

    /// Everything but unreserved characters, so `&`, `=`, `+` and `?` of the remote URL stay inside the value.
    private static func encode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}
