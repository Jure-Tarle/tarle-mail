import Foundation
import TMNetworking

/// Transport for the unauthenticated and sign-in calls. Unlike ``HTTPClient`` it returns every status
/// with its headers and body (the sign-in contract is spelled out in 401 and 403 messages) and never
/// follows redirects, so a password or key is never re-sent anywhere else and `301` can be read.
public protocol AuthTransport: Sendable {
    /// Throws ``AuthError/transport(_:)``, ``AuthError/responseTooLarge`` or `CancellationError`.
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

enum TransportSecurity {
    /// https, or any scheme on a loopback host (local contract tests against http://localhost).
    static func isAllowed(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" || isLoopback(url)
    }

    static func isLoopback(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1"].contains(host)
    }

    static func require(_ url: URL) throws(AuthError) {
        guard isAllowed(url) else { throw .insecureServer }
    }
}

public final class URLSessionAuthTransport: AuthTransport {
    static let maxBodyBytes = 64 * 1024

    private let session: URLSession

    /// Ephemeral, no cookies, no URL cache, no credential storage (same configuration as the API client).
    public init(configuration: URLSessionConfiguration = URLSessionHTTPClient.makeConfiguration()) {
        self.session = URLSession(configuration: configuration)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.httpBody = request.body
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        do {
            let (bytes, response) = try await session.bytes(for: urlRequest, delegate: NoRedirectDelegate())
            guard let http = response as? HTTPURLResponse else { throw AuthError.transport(.badServerResponse) }
            var body = Data()
            for try await byte in bytes {
                body.append(byte)
                if body.count > Self.maxBodyBytes { throw AuthError.responseTooLarge }
            }
            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                if let key = key as? String, let value = value as? String { headers[key] = value }
            }
            return HTTPResponse(status: http.statusCode, headers: headers, body: body)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw AuthError.transport(error.code)
        }
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

extension HTTPResponse {
    /// The `error` string of the server's JSON error bodies, lowercased for matching.
    var errorMessage: String {
        struct Body: Decodable { var error: String? }
        let parsed = try? JSONCoding.decoder().decode(Body.self, from: body)
        return (parsed?.error ?? "").lowercased()
    }

    /// `Retry-After` as delta-seconds or HTTP date.
    var retryAfter: Duration? {
        guard let value = header("retry-after")?.trimmingCharacters(in: .whitespaces) else { return nil }
        if let seconds = Int(value) { return seconds >= 0 ? .seconds(seconds) : nil }
        guard let date = try? Date(value, strategy: .http) else { return nil }
        return .seconds(max(0, date.timeIntervalSinceNow))
    }
}
