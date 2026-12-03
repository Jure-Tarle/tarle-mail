import Foundation
import os

public struct RetryPolicy: Sendable {
    public var maxRetries: Int
    /// Delay before retry n (0-based) is `baseDelay * 2^n`.
    public var baseDelay: Duration

    public init(maxRetries: Int = 2, baseDelay: Duration = .milliseconds(500)) {
        self.maxRetries = maxRetries
        self.baseDelay = baseDelay
    }

    public static let `default` = RetryPolicy()

    func delay(forRetry index: Int) -> Duration {
        baseDelay * Double(1 << index)
    }
}

public final class URLSessionHTTPClient: HTTPClient {
    private static let logger = Logger(subsystem: "TarleMail", category: "network")

    private static let retryableTransportCodes: Set<URLError.Code> = [
        .timedOut, .networkConnectionLost, .notConnectedToInternet,
        .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
    ]

    let session: URLSession
    private let retryPolicy: RetryPolicy

    /// Ephemeral, no cookies, no URL cache, no credential storage.
    public static func makeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        return configuration
    }

    public init(
        configuration: URLSessionConfiguration = URLSessionHTTPClient.makeConfiguration(),
        retryPolicy: RetryPolicy = .default
    ) {
        self.session = URLSession(configuration: configuration)
        self.retryPolicy = retryPolicy
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var attempt = 0
        while true {
            do {
                return try await sendOnce(request)
            } catch let error as HTTPError where request.idempotent
                && attempt < retryPolicy.maxRetries && Self.isRetryable(error) {
                let delay = retryPolicy.delay(forRetry: attempt)
                attempt += 1
                // The error is not logged: it may carry a response body.
                Self.logger.debug("retry \(attempt, privacy: .public)")
                try await Task.sleep(for: delay)
            }
        }
    }

    private static func isRetryable(_ error: HTTPError) -> Bool {
        switch error {
        case .server(let status, _): [502, 503, 504].contains(status)
        case .transport(let code): retryableTransportCodes.contains(code)
        default: false
        }
    }

    private func sendOnce(_ request: HTTPRequest) async throws -> HTTPResponse {
        if request.credential != nil, !Self.mayCarryCredential(request.url) {
            throw HTTPError.insecureTransport
        }
        let urlRequest = Self.urlRequest(for: request)
        let delegate = RequestDelegate(maxBytes: request.maxResponseBytes)
        Self.logger.debug(
            "\(request.method.rawValue, privacy: .public) \(request.url.absoluteString, privacy: .private)"
        )
        do {
            try await delegate.run(session.dataTask(with: urlRequest))
        } catch let error as URLError {
            // Our own cancellation (limit reached) is judged from the collected outcome below.
            if !delegate.outcome.cancelledByUs {
                if error.code == .cancelled { throw CancellationError() }
                throw HTTPError.transport(error.code)
            }
        }
        let outcome = delegate.outcome
        if outcome.refusedRedirect { throw HTTPError.invalidRedirect }
        if outcome.overflow { throw HTTPError.responseTooLarge }
        guard let http = outcome.response else { throw HTTPError.transport(.badServerResponse) }
        Self.logger.debug("status \(http.statusCode, privacy: .public)")
        let response = HTTPResponse(status: http.statusCode, headers: Self.stringHeaders(http), body: outcome.body)
        guard (200..<300).contains(http.statusCode) else {
            throw HTTPError.from(status: http.statusCode, headers: response.headers, body: response.body)
        }
        return response
    }

    static func urlRequest(for request: HTTPRequest) -> URLRequest {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.httpBody = request.body
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        if let credential = request.credential {
            urlRequest.setValue("Bearer \(credential.bearerKey)", forHTTPHeaderField: "Authorization")
        }
        return urlRequest
    }

    /// https, or any scheme on a loopback host (local contract tests against http://localhost).
    static func mayCarryCredential(_ url: URL) -> Bool {
        if url.scheme?.lowercased() == "https" { return true }
        guard let host = url.host()?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1"].contains(host)
    }

    static func stringHeaders(_ response: HTTPURLResponse) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let key = key as? String, let value = value as? String { result[key] = value }
        }
        return result
    }
}
