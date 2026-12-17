import Foundation
import Testing
import TMNetworking
@testable import TMServerAPI

@Test func moduleLinks() {
    #expect(TMServerAPIModule.name == "TMServerAPI")
}

@Suite struct EndpointTests {
    /// Method, path, query, body and headers match the docs, and the documented answer decodes.
    @Test(arguments: allCases)
    func requestMatchesDocAndAnswerDecodes(_ endpoint: APICase) async throws {
        let stub = Stub.make(status: endpoint.status, body: endpoint.response)
        try await endpoint.run(stub.client)

        let request = try #require(stub.requests.first)
        #expect(stub.requests.count == 1)
        #expect(request.method == endpoint.method)
        #expect(request.path == endpoint.path)
        #expect(request.query == endpoint.query)
        #expect(request.headers["Authorization"] == "Bearer \(Stub.key)")
        #expect(request.headers["Accept"] == "application/json")
        if let expected = endpoint.body {
            let expectedJSON = try #require(
                try JSONSerialization.jsonObject(with: Data(expected.utf8)) as? NSDictionary, "case body must be a JSON object")
            #expect(request.jsonBody == expectedJSON)
            #expect(request.headers["Content-Type"] == "application/json")
        } else {
            #expect(request.body == nil || request.body?.isEmpty == true)
        }
    }

    @Test(arguments: allCases)
    func forbiddenMapsToForbidden(_ endpoint: APICase) async throws {
        let stub = Stub.make(status: 403, body: #"{"error":"Forbidden"}"#)
        await #expect(throws: APIError.forbidden(message: "Forbidden")) { try await endpoint.run(stub.client) }
        #expect(stub.requests.count == 1)
    }

    @Test(arguments: allCases)
    func unauthorizedMapsToUnauthorized(_ endpoint: APICase) async throws {
        let stub = Stub.make(status: 401, body: #"{"error":"Unauthorized"}"#)
        await #expect(throws: APIError.unauthorized(message: "Unauthorized")) { try await endpoint.run(stub.client) }
    }

    @Test(arguments: allCases)
    func idempotentFlagMatchesSemantics(_ endpoint: APICase) async throws {
        let http = RecordingHTTP(status: endpoint.status, body: endpoint.response)
        let client = ServerAPIClient(
            baseURL: URL(string: "https://mail.example.com")!, credential: Credential(bearerKey: Stub.key), http: http)
        try await endpoint.run(client)
        let request = try #require(http.requests.withLock { $0.first })
        #expect(request.idempotent == endpoint.idempotent)
        #expect(request.method.rawValue == endpoint.method)
        #expect(request.credential == Credential(bearerKey: Stub.key))
        if endpoint.method == "GET" { #expect(request.idempotent) }
    }

    @Test func notFoundMapsToNotFoundAndOptionalReadsReturnNil() async throws {
        let stub = Stub.make(status: 404, body: #"{"error":"Message not found"}"#)
        await #expect(throws: APIError.notFound(message: "Message not found")) { try await stub.client.mailExtras.clearSnooze(messageID: "x") }
        // BIMI answers 404 with an empty body when the sender has no logo; no avatar is 404 as well.
        #expect(try await stub.client.mailExtras.bimiLogo(messageID: "x") == nil)
        #expect(try await stub.client.settings.avatar() == nil)
    }

    @Test func idsAreEscapedInThePath() async throws {
        let stub = Stub.make()
        try await stub.client.mailExtras.clearSnooze(messageID: "a/b c?d")
        #expect(stub.requests.first?.path == "/api/v1/messages/a%2Fb%20c%3Fd/snooze")
        #expect(stub.requests.first?.query.isEmpty == true)
    }

    @Test func baseURLWithTrailingSlashDoesNotDoubleSlash() async throws {
        let http = RecordingHTTP(body: #"{"mode":"ask"}"#)
        let slashed = ServerAPIClient(
            baseURL: URL(string: "https://mail.example.com/")!, credential: Credential(bearerKey: "k"), http: http)
        _ = try await slashed.settings.remoteContent()
        #expect(http.requests.withLock { $0.first?.url.absoluteString } == "https://mail.example.com/api/v1/settings/remote-content")
    }
}

@Suite struct ErrorMappingTests {
    @Test func badRequestCarriesServerMessage() async throws {
        let stub = Stub.make(status: 400, body: #"{"error":"Choose a future snooze time"}"#)
        let error = await #expect(throws: APIError.self) {
            try await stub.client.mailExtras.snooze(messageID: "m", until: .now)
        }
        #expect(error == .badRequest(message: "Choose a future snooze time"))
        #expect(error?.serverMessage == "Choose a future snooze time")
    }

    @Test func zodFlattenIsJoinedIntoOneLine() async throws {
        let stub = Stub.make(
            status: 400,
            body: #"{"error":{"formErrors":["Bad body"],"fieldErrors":{"subject":["Required"],"to":["At least one recipient is required"]}}}"#)
        let error = await #expect(throws: APIError.self) {
            try await stub.client.settings.updateCompose(ComposeSettingsUpdate(undoSendSeconds: 7))
        }
        #expect(error == .badRequest(message: "Bad body; subject: Required; to: At least one recipient is required"))
    }

    @Test func forbiddenCarriesServerMessage() async throws {
        let stub = Stub.make(status: 403, body: #"{"error":"Admin token required"}"#)
        let error = await #expect(throws: APIError.self) { try await stub.client.settings.compose() }
        #expect(error == .forbidden(message: "Admin token required"))
        #expect(error?.serverMessage == "Admin token required")
    }

    @Test func unauthorizedAndNotFoundWithoutJSONHaveNoMessage() async throws {
        let unauthorized = Stub.make(status: 401, headers: [:], body: "nope")
        let first = await #expect(throws: APIError.self) { try await unauthorized.client.settings.compose() }
        #expect(first == .unauthorized(message: nil))
        let missing = Stub.make(status: 404, headers: [:], body: "")
        let second = await #expect(throws: APIError.self) { try await missing.client.settings.compose() }
        #expect(second == .notFound(message: nil))
    }

    @Test func notFoundBodyIsCappedAt64KiB() async throws {
        let cap = HTTPError.maxErrorBodyBytes
        let stub = Stub.make(status: 404, headers: [:], data: Data(repeating: 65, count: cap * 2))
        let configuration = URLSessionHTTPClient.makeConfiguration()
        configuration.protocolClasses = [StubURLProtocol.self]
        let http = URLSessionHTTPClient(configuration: configuration)
        do {
            _ = try await http.send(HTTPRequest(url: URL(string: "https://\(stub.host)/x")!))
            Issue.record("expected 404")
        } catch let HTTPError.notFound(body) {
            #expect(body.count == cap)
        }
    }

    @Test func badRequestWithoutJSONHasNoMessage() async throws {
        let stub = Stub.make(status: 400, headers: [:], body: "oops")
        let error = await #expect(throws: APIError.self) { try await stub.client.settings.compose() }
        #expect(error == .badRequest(message: nil))
    }

    @Test func conflictKeepsMessageAndCode() async throws {
        let stub = Stub.make(status: 409, body: #"{"error":"Apply pending database migrations first","code":"MIGRATION_REQUIRED"}"#)
        let error = await #expect(throws: APIError.self) { try await stub.client.mailExtras.notes(messageID: "m") }
        #expect(error == .conflict(message: "Apply pending database migrations first", code: "MIGRATION_REQUIRED"))
    }

    @Test func conflictOfSchedule() async throws {
        let stub = Stub.make(status: 409, body: #"{"error":"This message is not scheduled"}"#)
        let error = await #expect(throws: APIError.self) {
            try await stub.client.mailExtras.reschedule(messageID: "m", to: .now)
        }
        #expect(error == .conflict(message: "This message is not scheduled", code: nil))
    }

    @Test func otherStatusesStayHTTPErrors() async throws {
        let limited = Stub.make(status: 429, headers: ["Retry-After": "60"], body: #"{"error":"Too many unsubscribe attempts"}"#)
        let rateLimited = await #expect(throws: APIError.self) { try await limited.client.mailExtras.unsubscribe(messageID: "m") }
        #expect(rateLimited == .other(.rateLimited(retryAfter: .seconds(60))))

        let large = Stub.make(status: 413, body: #"{"error":"File is too large"}"#)
        let tooLarge = await #expect(throws: APIError.self) {
            try await large.client.mailExtras.saveToDrive(messageID: "m", attachmentID: "a")
        }
        #expect(tooLarge == .other(.payloadTooLarge))

        let failing = Stub.make(status: 500, body: #"{"error":"Delivery failed"}"#)
        let server = await #expect(throws: APIError.self) { try await failing.client.mailExtras.sendNow(messageID: "m") }
        #expect(server?.serverMessage == "Delivery failed")
        #expect(failing.requests.count == 1, "send-now is not retried")
    }

    @Test func undecodableAnswerIsADecodingError() async throws {
        let stub = Stub.make(body: #"{"unexpected":true}"#)
        let error = await #expect(throws: APIError.self) { try await stub.client.me.profile() }
        guard case .other(.decoding)? = error else {
            Issue.record("expected decoding error, got \(String(describing: error))")
            return
        }
    }

    @Test func idempotentGETRetriesOn503ButPOSTDoesNot() async throws {
        let down = Stub.make(status: 503, body: "{}")
        await #expect(throws: APIError.self) { try await down.client.me.profile() }
        #expect(down.requests.count == 3)

        let post = Stub.make(status: 503, body: "{}")
        await #expect(throws: APIError.self) { try await post.client.mailExtras.sendNow(messageID: "m") }
        #expect(post.requests.count == 1)
    }

    @Test func transportFailureIsOtherTransport() async throws {
        let client = ServerAPIClient(
            baseURL: URL(string: "https://unregistered.stub.example")!, credential: Credential(bearerKey: "k"),
            http: {
                let configuration = URLSessionHTTPClient.makeConfiguration()
                configuration.protocolClasses = [StubURLProtocol.self]
                return URLSessionHTTPClient(configuration: configuration, retryPolicy: RetryPolicy(maxRetries: 0))
            }())
        let error = await #expect(throws: APIError.self) { try await client.me.profile() }
        #expect(error == .other(.transport(.cannotConnectToHost)))
    }
}

@Suite struct AdminTokenTests {
    @Test func tokenIsSentOnlyOnAdminRequests() async throws {
        let stub = Stub.make(adminToken: { "step-up-token" })
        _ = try await stub.client.perform(.get, ["api", "v1", "admin", "x"], admin: true)
        _ = try await stub.client.perform(.get, ["api", "v1", "me"])
        #expect(stub.requests[0].headers["X-Tarle-Admin-Token"] == "step-up-token")
        #expect(stub.requests[1].headers["X-Tarle-Admin-Token"] == nil)
    }

    @Test func adminRequestWithoutTokenGoesWithoutHeader() async throws {
        let stub = Stub.make(adminToken: { nil })
        _ = try await stub.client.perform(.get, ["api", "v1", "admin", "x"], admin: true)
        #expect(stub.requests[0].headers["X-Tarle-Admin-Token"] == nil)
        let none = Stub.make()
        _ = try await none.client.perform(.get, ["api", "v1", "admin", "x"], admin: true)
        #expect(none.requests[0].headers["X-Tarle-Admin-Token"] == nil)
    }
}

@Suite struct RemoteImageProxyTests {
    private let proxy = RemoteImageProxy(baseURL: URL(string: "https://mail.example.com")!)

    @Test func buildsProxyURLWithEncodedTarget() {
        let remote = URL(string: "https://img.example.org/a.png?w=100&h=50#frag")!
        let url = proxy.proxiedURL(for: remote)
        #expect(url.absoluteString == "https://mail.example.com/api/v1/remote-images?url=https%3A%2F%2Fimg.example.org%2Fa.png%3Fw%3D100%26h%3D50%23frag")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(items == [URLQueryItem(name: "url", value: remote.absoluteString)])
    }

    @Test func plusAndPercentSurvive() {
        let remote = URL(string: "https://img.example.org/a%20b.png?x=1+2")!
        let items = URLComponents(url: proxy.proxiedURL(for: remote), resolvingAgainstBaseURL: false)?.queryItems
        #expect(items?.first?.value == remote.absoluteString)
    }

    @Test func clientExposesTheSameProxyAndRewriteClosure() {
        let client = ServerAPIClient(
            baseURL: URL(string: "https://mail.example.com")!, credential: Credential(bearerKey: "k"), http: RecordingHTTP(body: "{}"))
        let remote = URL(string: "https://img.example.org/a.png")!
        #expect(client.remoteImages.rewrite(remote) == proxy.proxiedURL(for: remote))
        #expect(client.remoteImages.proxiedURL(for: remote).host() == "mail.example.com")
    }
}
