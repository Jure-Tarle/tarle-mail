import Foundation
import Synchronization
@testable import TMNetworking

enum StubResult: Sendable {
    case response(status: Int, headers: [String: String] = [:], body: Data = Data())
    case redirect(status: Int = 302, location: String)
    case failure(URLError.Code)
}

/// In-process server for `URLSession`. State is global, so suites using it must be `.serialized`.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    private struct State {
        var handler: (@Sendable (URLRequest) -> StubResult)?
        var requests: [URLRequest] = []
    }

    private static let state = Mutex(State())

    static func install(_ handler: @escaping @Sendable (URLRequest) -> StubResult) {
        state.withLock { $0 = State(handler: handler) }
    }

    static var requests: [URLRequest] {
        state.withLock { $0.requests }
    }

    static func makeClient(retryPolicy: RetryPolicy = RetryPolicy(maxRetries: 2, baseDelay: .zero)) -> URLSessionHTTPClient {
        let configuration = URLSessionHTTPClient.makeConfiguration()
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSessionHTTPClient(configuration: configuration, retryPolicy: retryPolicy)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.state.withLock { state -> (@Sendable (URLRequest) -> StubResult)? in
            state.requests.append(request)
            return state.handler
        }
        guard let url = request.url, let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        switch handler(request) {
        case let .response(status, headers, body):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case let .redirect(status, location):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Location": location])!
            // Like a real loader: the redirected request carries over the original headers.
            var next = URLRequest(url: URL(string: location)!)
            next.httpMethod = request.httpMethod
            next.allHTTPHeaderFields = request.allHTTPHeaderFields
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            // If the session refuses the redirect, the 3xx response itself is the final answer.
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case let .failure(code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }

    override func stopLoading() {}
}
