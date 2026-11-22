import Foundation
import Synchronization
import Testing
import TMNetworking
@testable import TMServerAPI

// Admin routes (B7 to B9) need a client that carries the admin token; the generic endpoint tests of the other
// groups run without one. The cases of the three admin groups are checked here against the same expectations.

let adminCases: [APICase] = adminUsersCases + adminDomainsCases + adminSystemCases

private let adminToken = "admin-token-123"
private let tokenHeader = "X-Tarle-Admin-Token"

@Suite struct AdminEndpointTests {
    @Test(arguments: adminCases)
    func requestMatchesDocCarriesTheAdminTokenAndAnswerDecodes(_ endpoint: APICase) async throws {
        let stub = Stub.make(status: endpoint.status, body: endpoint.response, adminToken: { adminToken })
        try await endpoint.run(stub.client)

        let request = try #require(stub.requests.first)
        #expect(stub.requests.count == 1)
        #expect(request.method == endpoint.method)
        #expect(request.path == endpoint.path)
        #expect(request.query == endpoint.query)
        #expect(request.headers["Authorization"] == "Bearer \(Stub.key)")
        #expect(request.headers[tokenHeader] == adminToken)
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

    @Test(arguments: adminCases)
    func rejectedAdminTokenMapsToTokenExpiredOrMissing(_ endpoint: APICase) async throws {
        for message in ["Invalid admin token", "Admin token required"] {
            let stub = Stub.make(status: 403, body: #"{"error":"\#(message)"}"#, adminToken: { adminToken })
            await #expect(throws: AdminAccessError.tokenExpiredOrMissing) { try await endpoint.run(stub.client) }
            #expect(stub.requests.count == 1)
        }
    }

    @Test(arguments: adminCases)
    func otherForbiddenStaysForbidden(_ endpoint: APICase) async throws {
        let stub = Stub.make(status: 403, body: #"{"error":"Forbidden"}"#, adminToken: { adminToken })
        await #expect(throws: APIError.forbidden(message: "Forbidden")) { try await endpoint.run(stub.client) }
    }

    @Test(arguments: adminCases)
    func unauthorizedMapsToUnauthorized(_ endpoint: APICase) async throws {
        let stub = Stub.make(status: 401, body: #"{"error":"Unauthorized"}"#, adminToken: { adminToken })
        await #expect(throws: APIError.unauthorized(message: "Unauthorized")) { try await endpoint.run(stub.client) }
    }

    @Test(arguments: adminCases)
    func idempotentFlagMatchesSemantics(_ endpoint: APICase) async throws {
        let http = RecordingHTTP(status: endpoint.status, body: endpoint.response)
        let client = ServerAPIClient(
            baseURL: URL(string: "https://mail.example.com")!, credential: Credential(bearerKey: Stub.key), http: http,
            adminToken: { adminToken })
        try await endpoint.run(client)
        let request = try #require(http.requests.withLock { $0.first })
        #expect(request.idempotent == endpoint.idempotent)
        #expect(request.method.rawValue == endpoint.method)
        if endpoint.method == "GET" { #expect(request.idempotent) }
    }

    @Test(arguments: adminCases)
    func withoutATokenNothingIsSent(_ endpoint: APICase) async throws {
        let noProvider = Stub.make(adminToken: nil)
        await #expect(throws: AdminAccessError.tokenExpiredOrMissing) { try await endpoint.run(noProvider.client) }
        #expect(noProvider.requests.isEmpty)

        let noToken = Stub.make(adminToken: { nil })
        await #expect(throws: AdminAccessError.tokenExpiredOrMissing) { try await endpoint.run(noToken.client) }
        #expect(noToken.requests.isEmpty)
    }

    @Test(arguments: allCases)
    func theAdminTokenNeverGoesToOtherRoutes(_ endpoint: APICase) async throws {
        let stub = Stub.make(status: endpoint.status, body: endpoint.response, adminToken: { adminToken })
        try await endpoint.run(stub.client)
        #expect(stub.requests.first?.headers[tokenHeader] == nil)
    }

    @Test func caseNamesAreUnique() {
        #expect(adminCases.count == Set(adminCases.map(\.name)).count, "case names are unique")
    }
}

@Suite struct AdminConflictTests {
    @Test func mxConflictCarriesTheForeignRecords() async throws {
        let body = #"{"error":"This domain has MX records for another mail service.","code":"MX_CONFLICT","records":[{"content":"mx.other-mail.test","priority":10}]}"#
        let stub = Stub.make(status: 409, body: body, adminToken: { adminToken })
        let error = await #expect(throws: MXConflictError.self) {
            try await stub.client.adminDomains.setSending(domainID: "dom_1", provider: .cloudflare)
        }
        #expect(error?.code == "MX_CONFLICT" && error?.message == "This domain has MX records for another mail service.")
        #expect(error?.records == [MXConflictError.Record(content: "mx.other-mail.test", priority: 10)])

        let setup = Stub.make(status: 409, body: body, adminToken: { adminToken })
        await #expect(throws: MXConflictError.self) {
            try await setup.client.adminDomains.runReceivingSetup(domainID: "dom_1", provider: .ses)
        }
    }

    @Test func connectConflictHasNoRecordsWhenTheServerListsNone() async throws {
        let stub = Stub.make(status: 409, body: #"{"error":"Existing MX records","code":"MX_RECORDS_CONFLICT"}"#, adminToken: { adminToken })
        let error = await #expect(throws: MXConflictError.self) {
            try await stub.client.adminDomains.connect(DomainConnect(hostname: "example.com"))
        }
        #expect(error?.code == "MX_RECORDS_CONFLICT" && error?.records.isEmpty == true)
    }

    @Test func otherConflictsStayAPIErrors() async throws {
        let stub = Stub.make(status: 409, body: #"{"error":"Another domain already uses this hostname"}"#, adminToken: { adminToken })
        let error = await #expect(throws: APIError.self) {
            try await stub.client.adminDomains.setTracking(domainID: "dom_1", hostname: "x.example.com")
        }
        #expect(error == .conflict(message: "Another domain already uses this hostname", code: nil))
    }

    @Test func credentialsAreRefusedByTheServerAsBadRequest() async throws {
        let stub = Stub.make(
            status: 400,
            body: #"{"error":"Provider credentials cannot be sent from the app. Enter them in the web administration.","code":"credentials_web_only"}"#,
            adminToken: { adminToken })
        let error = await #expect(throws: APIError.self) {
            try await stub.client.adminDomains.setSending(domainID: "dom_1", provider: .resend)
        }
        #expect(error == .badRequest(message: "Provider credentials cannot be sent from the app. Enter them in the web administration."))
    }

    @Test func missingRightsAndUnknownIdsKeepTheirServerText() async throws {
        let forbidden = Stub.make(status: 403, body: #"{"error":"Only the primary admin can manage admin accounts"}"#, adminToken: { adminToken })
        let denied = await #expect(throws: APIError.self) { try await forbidden.client.adminUsers.account(id: "usr_9") }
        #expect(denied == .forbidden(message: "Only the primary admin can manage admin accounts"))

        let missing = Stub.make(status: 404, body: #"{"error":"Account not found"}"#, adminToken: { adminToken })
        let notFound = await #expect(throws: APIError.self) { try await missing.client.adminUsers.account(id: "usr_9") }
        #expect(notFound == .notFound(message: "Account not found"))
    }
}

/// A clock the tests move by hand.
private final class TestClock: Sendable {
    private let current: Mutex<Date>
    init(_ start: Date) { current = Mutex(start) }
    var now: Date { current.withLock { $0 } }
    func advance(by seconds: TimeInterval) { current.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

@Suite struct AdminTokenStoreTests {
    private let start = date("2026-11-22T08:00:00.000Z")

    private func session(_ token: String = "tok", expiresIn seconds: TimeInterval = 3600, scopes: [String] = ["admin:users"]) -> AdminSession {
        AdminSession(token: token, scopes: scopes, expiresAt: start.addingTimeInterval(seconds))
    }

    @Test func holdsTheTokenUntilItExpires() async {
        let clock = TestClock(start)
        let store = AdminTokenStore(now: { clock.now })
        #expect(await store.token() == nil)
        await store.store(session())
        #expect(await store.token() == "tok")
        #expect(await store.tokenProvider() == "tok")
        clock.advance(by: 3599)
        #expect(await store.token() == "tok")
        clock.advance(by: 1)
        #expect(await store.token() == nil, "expired at the stated time")
        #expect(await store.session() == nil)
        #expect(await store.tokenProvider() == nil)
    }

    @Test func clearForgetsTheToken() async {
        let store = AdminTokenStore(now: { self.start })
        await store.store(session())
        await store.clear()
        #expect(await store.token() == nil)
    }

    @Test func aNewSessionReplacesTheOldOne() async {
        let store = AdminTokenStore(now: { self.start })
        await store.store(session("old"))
        await store.store(session("new", scopes: ["admin:users", "admin:system"]))
        #expect(await store.token() == "new")
        let current = await store.session()
        #expect(current?.allows(.system) == true && current?.allows(.domains) == false)
    }

    @Test func expiredTokenStopsTheRequestBeforeItIsSent() async throws {
        let clock = TestClock(start)
        let store = AdminTokenStore(now: { clock.now })
        await store.store(session(expiresIn: 60))
        let stub = Stub.make(body: #"{"accounts":[],"seats":{"limit":5,"used":0}}"#, adminToken: store.tokenProvider)

        _ = try await stub.client.adminUsers.accounts()
        #expect(stub.requests.count == 1 && stub.requests[0].headers[tokenHeader] == "tok")

        clock.advance(by: 60)
        await #expect(throws: AdminAccessError.tokenExpiredOrMissing) { try await stub.client.adminUsers.accounts() }
        await #expect(throws: AdminAccessError.tokenExpiredOrMissing) { try await stub.client.adminSystem.general() }
        #expect(stub.requests.count == 1, "nothing was sent with the expired token")

        // Routes outside the admin groups are unaffected.
        let other = Stub.make(body: #"{"mode":"ask"}"#, adminToken: store.tokenProvider)
        _ = try await other.client.settings.remoteContent()
        #expect(other.requests.count == 1 && other.requests[0].headers[tokenHeader] == nil)
    }

    @Test func sessionFlags() {
        let session = session(expiresIn: 100, scopes: ["admin:users", "admin:domains"])
        #expect(session.allows(.users) && session.allows(.domains) && !session.allows(.system))
        #expect(!session.isExpired(at: start) && !session.isExpired(at: start.addingTimeInterval(99)))
        #expect(session.isExpired(at: start.addingTimeInterval(100)))
    }
}

@Suite struct AdminSessionTests {
    private let sessionPath = "/api/v1/me/admin-session"
    private let sessionAnswer = #"{"adminToken":"adm_abc","scopes":["admin:users","admin:domains"],"expiresAt":"2026-11-22T20:00:00.000Z"}"#

    @Test func startSendsPasswordAndCodeWithoutAdminTokenAndDecodesTheSession() async throws {
        let stub = Stub.make(body: sessionAnswer, adminToken: { adminToken })
        let session = try await stub.client.me.startAdminSession(password: "pw", code: "123456")
        #expect(session == AdminSession(token: "adm_abc", scopes: ["admin:users", "admin:domains"], expiresAt: date("2026-11-22T20:00:00.000Z")))
        #expect(session.allows(.users) && session.allows(.domains) && !session.allows(.system))
        let request = try #require(stub.requests.first)
        #expect(request.method == "POST" && request.path == sessionPath)
        #expect(request.jsonBody == ["password": "pw", "code": "123456"])
        #expect(request.headers["Authorization"] == "Bearer \(Stub.key)")
        #expect(request.headers[tokenHeader] == nil, "signing in does not need, and must not send, an earlier token")
    }

    @Test func startIsNotRetried() async throws {
        let http = RecordingHTTP(body: sessionAnswer)
        let client = ServerAPIClient(baseURL: URL(string: "https://mail.example.com")!, credential: Credential(bearerKey: "k"), http: http)
        _ = try await client.me.startAdminSession(password: "pw", code: "123456")
        #expect(http.requests.withLock { $0.first?.idempotent } == false)
    }

    @Test(arguments: [
        (403, "totp_required", AdminSessionError.totpRequired),
        (403, "passkey_only", .passkeyOnly),
        (403, "device_key_required", .deviceKeyRequired),
        (403, "admin_required", .adminRequired),
        (403, "no_admin_scopes", .noAdminScopes),
        (401, "code_mismatch", .codeMismatch),
        (401, "verification_required", .verificationRequired),
        (400, "password_incorrect", .passwordIncorrect),
        (400, "invalid_request", .invalidRequest),
        (401, "Unauthorized", .api(.unauthorized(message: "Unauthorized"))),
        (403, "Forbidden", .api(.forbidden(message: "Forbidden"))),
    ] as [(Int, String, AdminSessionError)])
    func startErrorsAreTyped(status: Int, error: String, expected: AdminSessionError) async throws {
        let stub = Stub.make(status: status, body: #"{"error":"\#(error)"}"#)
        await #expect(throws: expected) { try await stub.client.me.startAdminSession(password: "pw", code: "1") }
    }

    @Test func rateLimitCarriesRetryAfter() async throws {
        let stub = Stub.make(
            status: 429, headers: ["Content-Type": "application/json", "Retry-After": "60"], body: #"{"error":"rate_limited"}"#)
        await #expect(throws: AdminSessionError.rateLimited(retryAfter: .seconds(60))) {
            try await stub.client.me.startAdminSession(password: "pw", code: "1")
        }
        #expect(stub.requests.count == 1)
    }

    @Test func endWithATokenRevokesThatToken() async throws {
        let stub = Stub.make(body: #"{"ok":true}"#, adminToken: { "other" })
        try await stub.client.me.endAdminSession(token: "adm_abc")
        let request = try #require(stub.requests.first)
        #expect(request.method == "DELETE" && request.path == sessionPath && request.headers[tokenHeader] == "adm_abc")
        #expect(request.body == nil || request.body?.isEmpty == true)
    }

    @Test func endWithoutATokenRevokesEveryTokenOfTheKey() async throws {
        let stub = Stub.make(body: #"{"ok":true}"#, adminToken: { "stored" })
        try await stub.client.me.endAdminSession()
        #expect(stub.requests.first?.headers[tokenHeader] == nil)
    }

    @Test func stepUpSendsTheActionAndTheAdminTokenAndReturnsTheGrant() async throws {
        let stub = Stub.make(body: #"{"stepUpToken":"step_abc_123"}"#, adminToken: { adminToken })
        let token = try await stub.client.me.stepUp(password: "pw", code: "123456", action: .passwordReset, targetUserID: "usr_1")
        #expect(token == "step_abc_123")
        let request = try #require(stub.requests.first)
        #expect(request.method == "POST" && request.path == "/api/v1/me/step-up" && request.headers[tokenHeader] == adminToken)
        #expect(request.jsonBody == ["password": "pw", "code": "123456", "action": "admin.password_reset", "targetUserId": "usr_1"])

        let recovery = Stub.make(body: #"{"stepUpToken":"step_def_456"}"#, adminToken: { adminToken })
        _ = try await recovery.client.me.stepUp(password: "pw", action: .recoveryLink, targetUserID: "usr_2")
        #expect(recovery.requests.first?.jsonBody == ["password": "pw", "action": "admin.recovery_link", "targetUserId": "usr_2"])
    }

    @Test func stepUpIsNotRetried() async throws {
        let http = RecordingHTTP(body: #"{"stepUpToken":"step_abc_123"}"#)
        let client = ServerAPIClient(
            baseURL: URL(string: "https://mail.example.com")!, credential: Credential(bearerKey: "k"), http: http,
            adminToken: { adminToken })
        _ = try await client.me.stepUp(password: "pw", action: .passwordReset, targetUserID: "usr_1")
        #expect(http.requests.withLock { $0.first?.idempotent } == false)
    }

    @Test(arguments: [
        (401, "verification_required", AdminSessionError.verificationRequired),
        (401, "code_mismatch", .codeMismatch),
        (400, "password_incorrect", .passwordIncorrect),
        (400, "invalid_request", .invalidRequest),
        (409, "verification_required", .verificationRequired),
    ] as [(Int, String, AdminSessionError)])
    func stepUpErrorsAreTyped(status: Int, error: String, expected: AdminSessionError) async throws {
        let stub = Stub.make(status: status, body: #"{"error":"\#(error)"}"#, adminToken: { adminToken })
        await #expect(throws: expected) {
            try await stub.client.me.stepUp(password: "pw", action: .passwordReset, targetUserID: "usr_1")
        }
    }

    @Test func stepUpWithAnExpiredAdminTokenIsAdminAccessErrorNotSessionError() async throws {
        let rejected = Stub.make(status: 403, body: #"{"error":"Invalid admin token"}"#, adminToken: { adminToken })
        await #expect(throws: AdminAccessError.tokenExpiredOrMissing) {
            try await rejected.client.me.stepUp(password: "pw", action: .passwordReset, targetUserID: "usr_1")
        }
        let none = Stub.make(adminToken: { nil })
        await #expect(throws: AdminAccessError.tokenExpiredOrMissing) {
            try await none.client.me.stepUp(password: "pw", action: .passwordReset, targetUserID: "usr_1")
        }
        #expect(none.requests.isEmpty)
    }

    @Test func stepUpRateLimitIsTyped() async throws {
        let stub = Stub.make(status: 429, headers: ["Content-Type": "application/json"], body: #"{"error":"rate_limited"}"#, adminToken: { adminToken })
        await #expect(throws: AdminSessionError.rateLimited(retryAfter: nil)) {
            try await stub.client.me.stepUp(password: "pw", action: .passwordReset, targetUserID: "usr_1")
        }
    }
}
