import Foundation

public enum HTTPMethod: String, Sendable, Hashable {
    case get = "GET"
    case head = "HEAD"
    case put = "PUT"
    case delete = "DELETE"
    case post = "POST"
    case patch = "PATCH"

    /// Safe to repeat without changing server state (RFC 9110 section 9.2.2).
    public var isIdempotent: Bool {
        switch self {
        case .get, .head, .put, .delete: true
        case .post, .patch: false
        }
    }
}

/// Bearer key for the `Authorization` header. Never printed or logged.
public struct Credential: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
    public let bearerKey: String

    public init(bearerKey: String) {
        self.bearerKey = bearerKey
    }

    public var description: String { "Credential(<redacted>)" }
    public var debugDescription: String { description }
}

public struct HTTPRequest: Sendable {
    public static let defaultMaxResponseBytes = 16 * 1024 * 1024

    public var method: HTTPMethod
    public var url: URL
    public var headers: [String: String]
    public var body: Data?
    public var credential: Credential?
    /// Only idempotent requests are retried automatically. Defaults to the method's semantics;
    /// set it explicitly for a POST that is safe to repeat (for example a JMAP read-only call).
    public var idempotent: Bool
    public var maxResponseBytes: Int

    public init(
        method: HTTPMethod = .get,
        url: URL,
        headers: [String: String] = [:],
        body: Data? = nil,
        credential: Credential? = nil,
        idempotent: Bool? = nil,
        maxResponseBytes: Int = HTTPRequest.defaultMaxResponseBytes
    ) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.credential = credential
        self.idempotent = idempotent ?? method.isIdempotent
        self.maxResponseBytes = maxResponseBytes
    }

    /// JSON request with `Content-Type` and `Accept` set. Keys stay camelCase as the server sends them.
    public static func json(
        _ method: HTTPMethod,
        url: URL,
        body: some Encodable,
        headers: [String: String] = [:],
        credential: Credential? = nil,
        idempotent: Bool? = nil,
        maxResponseBytes: Int = HTTPRequest.defaultMaxResponseBytes
    ) throws(HTTPError) -> HTTPRequest {
        let data: Data
        do {
            data = try JSONCoding.encoder().encode(body)
        } catch {
            throw HTTPError.decoding(String(describing: error))
        }
        var merged = ["Content-Type": "application/json", "Accept": "application/json"]
        merged.merge(headers) { _, new in new }
        return HTTPRequest(
            method: method, url: url, headers: merged, body: data, credential: credential,
            idempotent: idempotent, maxResponseBytes: maxResponseBytes
        )
    }
}

/// Plain `JSONEncoder`/`JSONDecoder`: the server uses camelCase JSON, so no key conversion.
public enum JSONCoding {
    public static func encoder() -> JSONEncoder { JSONEncoder() }
    public static func decoder() -> JSONDecoder { JSONDecoder() }
}
