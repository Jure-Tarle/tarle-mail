import Foundation
import Synchronization
import TMModel
import TMNetworking
@testable import TMJMAP

struct RecordedRequest: Sendable {
    var method: String
    var url: URL
    var headers: [String: String]
    var body: Data
}

enum StubResult: Sendable {
    case response(status: Int, headers: [String: String] = [:], body: Data = Data())
    case redirect(status: Int = 301, location: String)
    /// 200 `text/event-stream`, delivered chunk by chunk, then the connection ends.
    case stream(chunks: [Data])
    case failure(URLError.Code)

    static func json(_ text: String, status: Int = 200) -> StubResult {
        .response(status: status, headers: ["Content-Type": "application/json"], body: Data(text.utf8))
    }
}

/// In-process server for `URLSession`, keyed by host so test suites can run in parallel: every test gets its own
/// host and handler.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    final class Server: Sendable {
        let handler: @Sendable (RecordedRequest) -> StubResult
        let log = Mutex<[RecordedRequest]>([])

        init(handler: @escaping @Sendable (RecordedRequest) -> StubResult) {
            self.handler = handler
        }
    }

    private static let servers = Mutex<[String: Server]>([:])

    static func register(host: String, handler: @escaping @Sendable (RecordedRequest) -> StubResult) -> Server {
        let server = Server(handler: handler)
        servers.withLock { $0[host] = server }
        return server
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host(),
              let server = Self.servers.withLock({ $0[host] })
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let recorded = RecordedRequest(
            method: request.httpMethod ?? "GET", url: url, headers: request.allHTTPHeaderFields ?? [:],
            body: Self.body(of: request)
        )
        server.log.withLock { $0.append(recorded) }
        switch server.handler(recorded) {
        case let .response(status, headers, body):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case let .redirect(status, location):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Location": location])!
            var next = URLRequest(url: URL(string: location)!)
            next.httpMethod = request.httpMethod
            next.allHTTPHeaderFields = request.allHTTPHeaderFields
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case let .stream(chunks):
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks { client?.urlProtocol(self, didLoad: chunk) }
            client?.urlProtocolDidFinishLoading(self)
        case let .failure(code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }

    override func stopLoading() {}

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

/// A fake Tarle Mail server: `/.well-known/jmap` redirects to `/jmap/session`, which answers the Session built like
/// `session.ts`; `/jmap/api` hands the request to `api`.
final class FakeJMAPServer: Sendable {
    let host: String
    let baseURL: URL
    let server: StubURLProtocol.Server
    let sessionState = Locked("c1:1:0123456789abcdef")
    let sessionFetches = Locked(0)

    init(
        core: String = FakeJMAPServer.defaultCore,
        extraRoutes: @escaping @Sendable (RecordedRequest) -> StubResult? = { _ in nil },
        createdIds: [String: String]? = nil,
        api: @escaping @Sendable ([JMAPInvocation], RecordedRequest) -> [JMAPInvocation] = { _, _ in [] }
    ) {
        let host = "t\(UUID().uuidString.prefix(8).lowercased()).test"
        self.host = host
        self.baseURL = URL(string: "https://\(host)")!
        let origin = "https://\(host)"
        let state = sessionState
        let fetches = sessionFetches
        server = StubURLProtocol.register(host: host) { request in
            if let routed = extraRoutes(request) { return routed }
            switch (request.method, request.url.path) {
            case ("GET", "/.well-known/jmap"):
                return .redirect(location: "\(origin)/jmap/session")
            case ("GET", "/jmap/session"):
                fetches.withLock { $0 += 1 }
                return .json(Fixtures.session(origin: origin, core: core, state: state.withLock { $0 }))
            case ("POST", "/jmap/api"):
                guard let decoded = try? JSONDecoder().decode(DecodedRequest.self, from: request.body) else {
                    return .json(Fixtures.problem("notJSON", status: 400), status: 400)
                }
                let responses = api(decoded.methodCalls, request)
                return .json(Fixtures.envelope(responses, sessionState: state.withLock { $0 }, createdIds: createdIds))
            default:
                return .json(#"{"error":"Not found"}"#, status: 404)
            }
        }
    }

    var requests: [RecordedRequest] { server.log.withLock { $0 } }
    var apiRequests: [RecordedRequest] { requests.filter { $0.url.path == "/jmap/api" } }

    /// The calls of each API request, in order.
    var apiCalls: [[JMAPInvocation]] {
        apiRequests.map { (try? JSONDecoder().decode(DecodedRequest.self, from: $0.body).methodCalls) ?? [] }
    }

    func client(
        credential: String = "key-1", retries: Int = 2, serverURL: URL? = nil
    ) -> JMAPClient {
        let configuration = URLSessionHTTPClient.makeConfiguration()
        configuration.protocolClasses = [StubURLProtocol.self]
        return JMAPClient(
            serverURL: serverURL ?? baseURL, credential: Credential(bearerKey: credential),
            http: URLSessionHTTPClient(
                configuration: configuration, retryPolicy: RetryPolicy(maxRetries: retries, baseDelay: .zero)
            ),
            transferConfiguration: configuration
        )
    }

    static let defaultCore = """
        {"maxSizeUpload":10485760,"maxConcurrentUpload":4,"maxSizeRequest":10485760,"maxConcurrentRequests":4,\
        "maxCallsInRequest":32,"maxObjectsInGet":200,"maxObjectsInSet":100,\
        "collationAlgorithms":["i;ascii-casemap","i;unicode-casemap"]}
        """
}

/// Request as the server reads it.
struct DecodedRequest: Decodable {
    var using: [String]
    var methodCalls: [JMAPInvocation]
    var createdIds: [String: String]?
}

/// A mutable value shared with the stub's handler closures.
final class Locked<Value: Sendable>: Sendable {
    private let value: Mutex<Value>
    init(_ initial: Value) { value = Mutex(initial) }
    func withLock<R: Sendable>(_ body: (inout Value) -> R) -> R { value.withLock { body(&$0) } }
}
