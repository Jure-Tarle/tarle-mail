import Foundation
import Synchronization
import Testing
@testable import TMNetworking

private let credential = Credential(bearerKey: "secret-key")
private func url(_ string: String) -> URL { URL(string: string)! }

@Test func moduleLinks() {
    #expect(TMNetworkingModule.name == "TMNetworking")
}

@Suite(.serialized)
struct HTTPClientTests {
    // MARK: AC1 redirects

    @Test func crossHostRedirectDropsAuthorization() async throws {
        StubURLProtocol.install { request in
            request.url?.host() == "a.example"
                ? .redirect(location: "https://b.example/final")
                : .response(status: 200)
        }
        let response = try await StubURLProtocol.makeClient().send(
            HTTPRequest(url: url("https://a.example/start"), credential: credential))
        #expect(response.status == 200)
        let requests = StubURLProtocol.requests
        #expect(requests.count == 2)
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer secret-key")
        #expect(requests[1].url?.host() == "b.example")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func crossHostRedirectDropsTheAdminToken() async throws {
        StubURLProtocol.install { request in
            request.url?.host() == "a.example"
                ? .redirect(location: "https://b.example/final")
                : .response(status: 200)
        }
        _ = try await StubURLProtocol.makeClient().send(
            HTTPRequest(url: url("https://a.example/start"), headers: ["X-Tarle-Admin-Token": "admintok"], credential: credential))
        let requests = StubURLProtocol.requests
        #expect(requests[0].value(forHTTPHeaderField: "X-Tarle-Admin-Token") == "admintok")
        #expect(requests[1].url?.host() == "b.example")
        #expect(requests[1].value(forHTTPHeaderField: "X-Tarle-Admin-Token") == nil)
    }

    @Test func differentPortDropsAuthorization() async throws {
        StubURLProtocol.install { request in
            request.url?.port == nil
                ? .redirect(location: "https://a.example:8443/final")
                : .response(status: 200)
        }
        _ = try await StubURLProtocol.makeClient().send(
            HTTPRequest(url: url("https://a.example/start"), credential: credential))
        #expect(StubURLProtocol.requests[1].value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func sameHostRedirectKeepsAuthorization() async throws {
        StubURLProtocol.install { request in
            request.url?.path == "/start"
                ? .redirect(location: "https://a.example/final")
                : .response(status: 200)
        }
        _ = try await StubURLProtocol.makeClient().send(
            HTTPRequest(url: url("https://a.example/start"), credential: credential))
        let requests = StubURLProtocol.requests
        #expect(requests.count == 2)
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer secret-key")
    }

    @Test func httpsToHttpDowngradeIsRefused() async {
        StubURLProtocol.install { request in
            request.url?.scheme == "https"
                ? .redirect(location: "http://a.example/final")
                : .response(status: 200)
        }
        await #expect(throws: HTTPError.invalidRedirect) {
            try await StubURLProtocol.makeClient().send(
                HTTPRequest(url: url("https://a.example/start"), credential: credential))
        }
        #expect(StubURLProtocol.requests.count == 1)
    }

    // MARK: AC2 rate limiting

    @Test func rateLimitedParsesDeltaSeconds() async {
        StubURLProtocol.install { _ in .response(status: 429, headers: ["Retry-After": "60"]) }
        await #expect(throws: HTTPError.rateLimited(retryAfter: .seconds(60))) {
            try await StubURLProtocol.makeClient().send(HTTPRequest(url: url("https://a.example/")))
        }
        // 429 is surfaced to the caller, never retried automatically.
        #expect(StubURLProtocol.requests.count == 1)
    }

    @Test func rateLimitedParsesHTTPDate() async throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let header = formatter.string(from: Date.now.addingTimeInterval(120))
        StubURLProtocol.install { _ in .response(status: 429, headers: ["Retry-After": header]) }
        do {
            _ = try await StubURLProtocol.makeClient().send(HTTPRequest(url: url("https://a.example/")))
            Issue.record("expected rateLimited")
        } catch let HTTPError.rateLimited(retryAfter) {
            let seconds = try #require(retryAfter).components.seconds
            #expect((110...120).contains(seconds))
        }
    }

    @Test func retryAfterParsingEdgeCases() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(RetryAfter.parse(" 5 ", now: now) == .seconds(5))
        #expect(RetryAfter.parse("-1", now: now) == nil)
        #expect(RetryAfter.parse("soon", now: now) == nil)
        // A date in the past means "no wait".
        #expect(RetryAfter.parse("Sun, 06 Nov 1994 08:49:37 GMT", now: now) == .seconds(0))
        #expect(HTTPError.from(status: 429, headers: [:]) == .rateLimited(retryAfter: nil))
    }

    // MARK: AC3 retry policy

    @Test func nonIdempotentPostIsNotRetried() async {
        StubURLProtocol.install { _ in .response(status: 503) }
        await #expect(throws: HTTPError.server(status: 503, body: Data())) {
            try await StubURLProtocol.makeClient().send(
                HTTPRequest(method: .post, url: url("https://a.example/"), body: Data("{}".utf8)))
        }
        #expect(StubURLProtocol.requests.count == 1)
    }

    @Test func nonIdempotentPostIsNotRetriedOnTransportError() async {
        StubURLProtocol.install { _ in .failure(.networkConnectionLost) }
        await #expect(throws: HTTPError.transport(.networkConnectionLost)) {
            try await StubURLProtocol.makeClient().send(HTTPRequest(method: .post, url: url("https://a.example/")))
        }
        #expect(StubURLProtocol.requests.count == 1)
    }

    @Test func idempotentGetIsRetriedTwiceThenFails() async {
        StubURLProtocol.install { _ in .response(status: 503) }
        await #expect(throws: HTTPError.server(status: 503, body: Data())) {
            try await StubURLProtocol.makeClient().send(HTTPRequest(url: url("https://a.example/")))
        }
        #expect(StubURLProtocol.requests.count == 3)
    }

    @Test func idempotentGetRecoversAfterTransientFailure() async throws {
        let calls = Mutex(0)
        StubURLProtocol.install { _ in
            let n = calls.withLock { $0 += 1; return $0 }
            return n == 1 ? .failure(.timedOut) : n == 2 ? .response(status: 502) : .response(status: 200, body: Data("ok".utf8))
        }
        let response = try await StubURLProtocol.makeClient().send(HTTPRequest(url: url("https://a.example/")))
        #expect(response.status == 200)
        #expect(String(decoding: response.body, as: UTF8.self) == "ok")
        #expect(StubURLProtocol.requests.count == 3)
    }

    @Test func explicitlyIdempotentPostIsRetried() async {
        StubURLProtocol.install { _ in .response(status: 504) }
        await #expect(throws: HTTPError.server(status: 504, body: Data())) {
            try await StubURLProtocol.makeClient().send(
                HTTPRequest(method: .post, url: url("https://a.example/"), idempotent: true))
        }
        #expect(StubURLProtocol.requests.count == 3)
    }

    @Test func clientErrorsAreNotRetried() async {
        StubURLProtocol.install { _ in .response(status: 500) }
        await #expect(throws: HTTPError.server(status: 500, body: Data())) {
            try await StubURLProtocol.makeClient().send(HTTPRequest(url: url("https://a.example/")))
        }
        #expect(StubURLProtocol.requests.count == 1)
    }

    @Test func backoffDoubles() {
        let policy = RetryPolicy(maxRetries: 2, baseDelay: .milliseconds(500))
        #expect(policy.delay(forRetry: 0) == .milliseconds(500))
        #expect(policy.delay(forRetry: 1) == .milliseconds(1000))
    }

    // MARK: AC4 status mapping

    @Test(arguments: [
        (401, HTTPError.unauthorized(body: Data())),
        (403, HTTPError.forbidden(body: Data())),
        (404, HTTPError.notFound(body: Data())),
        (413, HTTPError.payloadTooLarge),
        (418, HTTPError.client(status: 418, body: Data())),
        (302, HTTPError.server(status: 302, body: Data())),
    ])
    func statusMapping(status: Int, expected: HTTPError) async {
        StubURLProtocol.install { _ in .response(status: status) }
        await #expect(throws: expected) {
            try await StubURLProtocol.makeClient().send(HTTPRequest(url: url("https://a.example/")))
        }
        #expect(StubURLProtocol.requests.count == 1)
    }

    @Test func transportErrorIsMapped() async {
        StubURLProtocol.install { _ in .failure(.secureConnectionFailed) }
        await #expect(throws: HTTPError.transport(.secureConnectionFailed)) {
            try await StubURLProtocol.makeClient().send(HTTPRequest(url: url("https://a.example/")))
        }
        // TLS failures are not transient.
        #expect(StubURLProtocol.requests.count == 1)
    }

    // MARK: Error bodies

    @Test func clientErrorCarriesBody() async {
        let problem = Data(#"{"type":"urn:ietf:params:jmap:error:notRequest"}"#.utf8)
        StubURLProtocol.install { _ in .response(status: 422, body: problem) }
        await #expect(throws: HTTPError.client(status: 422, body: problem)) {
            try await StubURLProtocol.makeClient().send(HTTPRequest(url: url("https://a.example/")))
        }
    }

    @Test func serverErrorCarriesBodyAfterRetries() async {
        let body = Data("upstream down".utf8)
        StubURLProtocol.install { _ in .response(status: 503, body: body) }
        await #expect(throws: HTTPError.server(status: 503, body: body)) {
            try await StubURLProtocol.makeClient().send(HTTPRequest(url: url("https://a.example/")))
        }
        #expect(StubURLProtocol.requests.count == 3)
    }

    @Test func errorBodyIsCappedAt64KiB() async throws {
        let cap = HTTPError.maxErrorBodyBytes
        StubURLProtocol.install { _ in .response(status: 400, body: Data(repeating: 7, count: cap * 2)) }
        do {
            _ = try await StubURLProtocol.makeClient().send(HTTPRequest(url: url("https://a.example/")))
            Issue.record("expected client error")
        } catch let HTTPError.client(status, body) {
            #expect(status == 400)
            #expect(body.count == cap)
        }
    }

    // MARK: Credential transport

    @Test func credentialOverPlainHTTPIsRefused() async {
        StubURLProtocol.install { _ in .response(status: 200) }
        await #expect(throws: HTTPError.insecureTransport) {
            try await StubURLProtocol.makeClient().send(
                HTTPRequest(url: url("http://a.example/"), credential: credential))
        }
        #expect(StubURLProtocol.requests.isEmpty)
    }

    @Test(arguments: ["http://localhost:3000/api", "http://127.0.0.1:3000/api", "http://[::1]:3000/api"])
    func releaseBuildsRefuseLoopbackHTTPToo(address: String) {
        #expect(CredentialTransport.isAllowed(url(address), allowingLoopbackHTTP: false) == false)
        #expect(CredentialTransport.isAllowed(url("https://localhost:3000/api"), allowingLoopbackHTTP: false))
        #expect(CredentialTransport.allowsLoopbackHTTP, "debug builds keep the exception for the contract tests")
    }

    @Test(arguments: ["http://localhost:3000/api", "http://127.0.0.1:3000/api", "http://[::1]:3000/api"])
    func credentialOverLoopbackHTTPIsAllowed(address: String) async throws {
        StubURLProtocol.install { _ in .response(status: 200) }
        _ = try await StubURLProtocol.makeClient().send(HTTPRequest(url: url(address), credential: credential))
        #expect(StubURLProtocol.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer secret-key")
    }

    @Test func plainHTTPWithoutCredentialIsAllowed() async throws {
        StubURLProtocol.install { _ in .response(status: 200) }
        let response = try await StubURLProtocol.makeClient().send(HTTPRequest(url: url("http://a.example/")))
        #expect(response.status == 200)
    }

    // MARK: AC5 response size limit

    @Test func largeResponseWithContentLengthIsRejected() async {
        StubURLProtocol.install { _ in
            .response(status: 200, headers: ["Content-Length": "100"], body: Data(repeating: 1, count: 100))
        }
        await #expect(throws: HTTPError.responseTooLarge) {
            try await StubURLProtocol.makeClient().send(
                HTTPRequest(url: url("https://a.example/"), maxResponseBytes: 50))
        }
    }

    @Test func largeResponseWithoutContentLengthIsRejected() async {
        StubURLProtocol.install { _ in .response(status: 200, body: Data(repeating: 1, count: 100)) }
        await #expect(throws: HTTPError.responseTooLarge) {
            try await StubURLProtocol.makeClient().send(
                HTTPRequest(url: url("https://a.example/"), maxResponseBytes: 50))
        }
    }

    @Test func multiMegabyteResponseWithinLimitIsReadQuickly() async throws {
        let size = 8 * 1024 * 1024
        StubURLProtocol.install { _ in .response(status: 200, body: Data(repeating: 1, count: size)) }
        let response = try await StubURLProtocol.makeClient().send(HTTPRequest(url: url("https://a.example/")))
        #expect(response.body.count == size)
    }

    @Test func responseAtLimitIsAccepted() async throws {
        StubURLProtocol.install { _ in .response(status: 200, body: Data(repeating: 1, count: 50)) }
        let response = try await StubURLProtocol.makeClient().send(
            HTTPRequest(url: url("https://a.example/"), maxResponseBytes: 50))
        #expect(response.body.count == 50)
    }

    // MARK: Auth, JSON, session hygiene

    @Test func bearerAuthorizationIsApplied() async throws {
        StubURLProtocol.install { _ in .response(status: 200) }
        _ = try await StubURLProtocol.makeClient().send(
            HTTPRequest(url: url("https://a.example/"), headers: ["Authorization": "Basic nope"], credential: credential))
        #expect(StubURLProtocol.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer secret-key")
    }

    @Test func credentialIsRedactedInDescriptions() {
        #expect(!"\(credential)".contains("secret-key"))
        #expect(!String(reflecting: credential).contains("secret-key"))
    }

    struct Payload: Codable, Equatable {
        var accountId: String
        var unreadCount: Int
    }

    @Test func jsonRoundTripKeepsCamelCase() async throws {
        StubURLProtocol.install { _ in
            .response(status: 200, headers: ["Content-Type": "application/json"],
                      body: Data(#"{"accountId":"a1","unreadCount":3}"#.utf8))
        }
        let request = try HTTPRequest.json(.post, url: url("https://a.example/"), body: Payload(accountId: "a1", unreadCount: 3))
        #expect(String(decoding: request.body ?? Data(), as: UTF8.self).contains("\"accountId\""))
        #expect(request.headers["Content-Type"] == "application/json")
        #expect(!request.idempotent)
        let payload: Payload = try await StubURLProtocol.makeClient().send(request)
        #expect(payload == Payload(accountId: "a1", unreadCount: 3))
    }

    @Test func malformedJSONThrowsDecoding() async {
        StubURLProtocol.install { _ in .response(status: 200, body: Data("not json".utf8)) }
        do {
            let _: Payload = try await StubURLProtocol.makeClient().send(HTTPRequest(url: url("https://a.example/")))
            Issue.record("expected decoding error")
        } catch {
            guard case .decoding = error as? HTTPError else {
                Issue.record("wrong error \(error)")
                return
            }
        }
    }

    @Test func sessionConfigurationHasNoCookiesOrCache() {
        let configuration = URLSessionHTTPClient.makeConfiguration()
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.urlCache == nil)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
    }
}
