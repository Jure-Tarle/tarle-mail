import Foundation
import Synchronization
import TMNetworking
import TMServerAPI

struct RecordedRequest: Sendable {
    var method: String
    /// Percent-encoded path as sent.
    var path: String
    var query: [String: String]
    var headers: [String: String]
    var body: Data?

    var jsonBody: NSDictionary? {
        guard let body, !body.isEmpty else { return nil }
        return (try? JSONSerialization.jsonObject(with: body)) as? NSDictionary
    }
}

/// In-process server for `URLSession`. Stubs and recordings are keyed by host, so every test uses its own host
/// (`Stub.make`) and tests can run in parallel.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Entry {
        var status: Int
        var headers: [String: String]
        var body: Data
        var requests: [RecordedRequest] = []
    }

    private static let entries = Mutex<[String: Entry]>([:])

    static func register(host: String, status: Int, headers: [String: String], body: Data) {
        entries.withLock { $0[host] = Entry(status: status, headers: headers, body: body) }
    }

    static func requests(host: String) -> [RecordedRequest] {
        entries.withLock { $0[host]?.requests ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host() else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let recorded = RecordedRequest(
            method: request.httpMethod ?? "GET",
            path: URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path,
            query: Dictionary(
                (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
                uniquingKeysWith: { _, last in last }),
            headers: request.allHTTPHeaderFields ?? [:],
            body: Self.bodyData(request))
        let entry = Self.entries.withLock { entries -> Entry? in
            entries[host]?.requests.append(recorded)
            return entries[host]
        }
        guard let entry else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: entry.status, httpVersion: "HTTP/1.1", headerFields: entry.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: entry.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func bodyData(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

/// A client wired to the stub, with its own host.
struct Stub {
    let host: String
    let client: ServerAPIClient

    static let key = "device-key-123"

    static func make(
        status: Int = 200, headers: [String: String] = ["Content-Type": "application/json"], body: String = "{}",
        adminToken: ServerAPIClient.AdminTokenProvider? = nil
    ) -> Stub {
        make(status: status, headers: headers, data: Data(body.utf8), adminToken: adminToken)
    }

    static func make(
        status: Int = 200, headers: [String: String] = ["Content-Type": "application/json"], data: Data,
        adminToken: ServerAPIClient.AdminTokenProvider? = nil
    ) -> Stub {
        let host = "h" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "") + ".stub.example"
        StubURLProtocol.register(host: host, status: status, headers: headers, body: data)
        let configuration = URLSessionHTTPClient.makeConfiguration()
        configuration.protocolClasses = [StubURLProtocol.self]
        let http = URLSessionHTTPClient(configuration: configuration, retryPolicy: RetryPolicy(maxRetries: 2, baseDelay: .zero))
        let client = ServerAPIClient(
            baseURL: URL(string: "https://\(host)")!, credential: Credential(bearerKey: key), http: http, adminToken: adminToken)
        return Stub(host: host, client: client)
    }

    var requests: [RecordedRequest] { StubURLProtocol.requests(host: host) }
}

/// Records what the client hands to its transport, for the flags `URLSession` hides (`idempotent`).
final class RecordingHTTP: HTTPClient {
    let requests = Mutex<[HTTPRequest]>([])
    private let response: HTTPResponse

    init(status: Int = 200, body: String) {
        response = HTTPResponse(status: status, headers: ["content-type": "application/json"], body: Data(body.utf8))
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.withLock { $0.append(request) }
        return response
    }
}
