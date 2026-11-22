import Foundation

/// Transport seam for all server calls. Implementations throw ``HTTPError`` (or `CancellationError`).
public protocol HTTPClient: Sendable {
    /// Returns the response for 2xx statuses; other statuses throw the mapped ``HTTPError``.
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

extension HTTPClient {
    public func send<T: Decodable>(_ request: HTTPRequest, as type: T.Type = T.self) async throws -> T {
        try await send(request).decode(type)
    }
}
