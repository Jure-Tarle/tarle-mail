import Foundation
import Synchronization
import TMNetworking
@testable import TMAuth

enum StubResult: Sendable {
    case response(status: Int, headers: [String: String] = [:], body: Data = Data())
    /// Like a real server redirect: the URL loader sees the redirect and asks its delegate.
    case redirect(status: Int = 301, location: String)
    case failure(URLError.Code)
}

struct RecordedRequest: Sendable {
    var request: URLRequest
    var body: Data?

    var method: String { request.httpMethod ?? "" }
    var path: String { request.url?.path ?? "" }
    func header(_ name: String) -> String? { request.value(forHTTPHeaderField: name) }
    var bodyJSON: [String: Any]? {
        body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}

/// In-process server for `URLSession`, keyed by a unique host per instance so tests can run in parallel.
final class StubServer: Sendable {
    private struct Entry {
        var handler: @Sendable (RecordedRequest) -> StubResult
        var requests: [RecordedRequest] = []
    }

    private static let entries = Mutex<[String: Entry]>([:])
    private static let counter = Mutex(0)

    let host: String

    /// `host` defaults to a unique name; pass `"localhost"` to test the loopback exemption (one test only).
    init(host: String? = nil, handler: @escaping @Sendable (RecordedRequest) -> StubResult) {
        self.host = host ?? "stub\(Self.counter.withLock { value -> Int in value += 1; return value }).example"
        Self.entries.withLock { $0[self.host] = Entry(handler: handler) }
    }

    deinit {
        Self.entries.withLock { _ = $0.removeValue(forKey: host) }
    }

    var url: URL { URL(string: "https://\(host)")! }

    var requests: [RecordedRequest] {
        Self.entries.withLock { $0[host]?.requests ?? [] }
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionHTTPClient.makeConfiguration()
        configuration.protocolClasses = [StubProtocol.self]
        return configuration
    }

    var transport: URLSessionAuthTransport { URLSessionAuthTransport(configuration: Self.configuration()) }

    var client: URLSessionHTTPClient {
        URLSessionHTTPClient(configuration: Self.configuration(), retryPolicy: RetryPolicy(maxRetries: 0))
    }

    fileprivate static func handle(_ record: RecordedRequest) -> StubResult? {
        guard let host = record.request.url?.host() else { return nil }
        return entries.withLock { entries -> StubResult? in
            guard entries[host] != nil else { return nil }
            entries[host]!.requests.append(record)
            return entries[host]!.handler(record)
        }
    }
}

func jsonData(_ object: Any) -> Data {
    try! JSONSerialization.data(withJSONObject: object)
}

private final class StubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let result = StubServer.handle(RecordedRequest(request: request, body: readBody())) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        switch result {
        case let .response(status, headers, body):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case let .redirect(status, location):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Location": location])!
            var next = URLRequest(url: URL(string: location, relativeTo: url)!)
            next.httpMethod = request.httpMethod
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            // If the session refuses the redirect, the 3xx response itself is the final answer.
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case let .failure(code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }

    override func stopLoading() {}

    private func readBody() -> Data? {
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
