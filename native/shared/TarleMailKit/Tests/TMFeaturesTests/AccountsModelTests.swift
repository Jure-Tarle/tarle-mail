import Foundation
import Testing
import TMAuth
import TMModel
import TMNetworking
import TMStore
@testable import TMFeatures

private let deviceSuccess = """
    {"ok":true,"key":"ep_k","keyId":"k1","email":"jure@example.com","scopes":["jmap","settings"],
     "sessionUrl":"https://mail.example.test/jmap/session"}
    """

@MainActor
struct AccountsModelTests {
    struct Setup {
        let model: AccountsModel
        let environment: AppEnvironment
        let auth: FakeAuthTransport
        let http: FakeHTTP
        let credentials: InMemoryCredentialStore
        let ticks: AsyncStream<Void>.Continuation
    }

    private func setup() -> Setup {
        let auth = FakeAuthTransport()
        let http = FakeHTTP()
        let credentials = InMemoryCredentialStore()
        let (stream, ticks) = AsyncStream<Void>.makeStream()
        auth.on("GET", "/.well-known/jmap") { _ in HTTPResponse(status: 301, headers: ["Location": "/jmap/session"]) }
        http.json("GET", "/api/v1/me", profileJSON())
        http.json("DELETE", "/api/auth/device", #"{"ok":true}"#)
        let configuration = AppEnvironmentConfiguration(
            container: FileManager.default.temporaryDirectory.appending(path: "tm-accounts-\(UUID().uuidString)"),
            http: http, authTransport: auth, credentials: credentials, registry: InMemoryAccountRegistry(),
            makeServices: { _, _, _ in
                Fixture.services(
                    store: try AccountStore.inMemory(), service: FakeMailService(), backend: FakeBackend(), http: http,
                    permissions: PermissionBook(), clock: TestClock())
            })
        let environment = AppEnvironment(configuration: configuration)
        // One tick per second of a rate limit countdown.
        let model = AccountsModel(
            environment: environment, deviceName: "Test Mac", sleep: { _ in for await _ in stream { return } })
        return Setup(model: model, environment: environment, auth: auth, http: http, credentials: credentials, ticks: ticks)
    }

    private func reachCredentials(_ s: Setup) async {
        await s.model.submitServer("mail.example.test")
    }

    // MARK: Step 1: discovery

    @Test func foundServerLeadsToCredentials() async {
        let s = setup()
        await s.model.submitServer("mail.example.test")
        #expect(s.model.step == .credentials(server: URL(string: "https://mail.example.test")!))
        #expect(s.model.problem == nil)
        #expect(!s.model.isBusy)
    }

    @Test func otherServerIsNotTarleMail() async {
        let s = setup()
        s.auth.respond("GET", "/.well-known/jmap", status: 404)
        await s.model.submitServer("mail.example.test")
        #expect(s.model.step == .server)
        #expect(s.model.problem == .notTarleMail)
    }

    @Test func unreachableServerKeepsTheCode() async {
        let s = setup()
        s.auth.on("GET", "/.well-known/jmap") { _ in throw AuthError.transport(.cannotFindHost) }
        await s.model.submitServer("mail.example.test")
        #expect(s.model.problem == .unreachable(.cannotFindHost))
    }

    @Test func plainHttpAndGarbageAreRefused() async {
        let s = setup()
        await s.model.submitServer("http://mail.example.test")
        #expect(s.model.problem == .insecureServer)
        await s.model.submitServer("")
        #expect(s.model.problem == .invalidServerAddress)
        #expect(s.model.step == .server)
    }

    @Test func serverSuggestionsComeFromTheEmailDomain() {
        let s = setup()
        let urls = s.model.serverSuggestions(forEmail: "jure@example.com").map(\.absoluteString)
        #expect(urls == ["https://mail.example.com", "https://example.com"])
    }

    // MARK: Step 2: device login

    @Test func deviceLoginFinishesAndAddsTheAccount() async throws {
        let s = setup()
        s.auth.respond("POST", "/api/auth/device", status: 200, body: deviceSuccess)
        await reachCredentials(s)
        await s.model.submitCredentials(email: "jure@example.com", password: "hunter2")

        #expect(s.model.step == .finished(AccountID(rawValue: "u1")))
        #expect(s.model.accounts.map(\.email) == ["jure@example.com"])
        #expect(s.model.accounts.first?.keyKind == .device)
        let stored = try #require(try s.credentials.load(for: AccountID(rawValue: "u1")))
        #expect(stored.key == "ep_k")
        let body = try #require(s.auth.requests("POST", "/api/auth/device").first?.body)
        #expect(String(decoding: body, as: UTF8.self).contains("\"deviceName\":\"Test Mac\""))
        for session in s.environment.sessions { await session.stop() }
    }

    @Test func wrongPasswordAndDisabledAccountAreShown() async {
        let s = setup()
        s.auth.respond("POST", "/api/auth/device", status: 401, body: #"{"error":"Invalid credentials"}"#)
        await reachCredentials(s)
        await s.model.submitCredentials(email: "jure@example.com", password: "nope")
        #expect(s.model.problem == .invalidCredentials)
        #expect(s.model.step == .credentials(server: URL(string: "https://mail.example.test")!))

        s.auth.respond("POST", "/api/auth/device", status: 403, body: #"{"error":"Account disabled"}"#)
        await s.model.submitCredentials(email: "jure@example.com", password: "x")
        #expect(s.model.problem == .accountDisabled)
    }

    @Test func serverErrorIsShownWithItsStatus() async {
        let s = setup()
        s.auth.respond("POST", "/api/auth/device", status: 500)
        await reachCredentials(s)
        await s.model.submitCredentials(email: "jure@example.com", password: "x")
        #expect(s.model.problem == .server(status: 500))
    }

    // MARK: Step 3: second factor

    @Test func mfaAsksForTheCodeThenFinishes() async {
        let s = setup()
        s.auth.respond("POST", "/api/auth/device", status: 200, body: #"{"ok":true,"mfaRequired":true,"challengeToken":"c1"}"#)
        await reachCredentials(s)
        await s.model.submitCredentials(email: "jure@example.com", password: "x")
        #expect(s.model.step == .code(server: URL(string: "https://mail.example.test")!))

        s.auth.respond("POST", "/api/auth/device", status: 401, body: #"{"error":"That code did not match"}"#)
        await s.model.submitCode("000000")
        #expect(s.model.problem == .codeMismatch)
        // One code per challenge: a wrong code goes back to the password for a fresh challenge.
        #expect(s.model.step == .credentials(server: URL(string: "https://mail.example.test")!))

        s.auth.respond("POST", "/api/auth/device", status: 200, body: #"{"ok":true,"mfaRequired":true,"challengeToken":"c2"}"#)
        await s.model.submitCredentials(email: "jure@example.com", password: "x")
        #expect(s.model.step == .code(server: URL(string: "https://mail.example.test")!))
        s.auth.respond("POST", "/api/auth/device", status: 200, body: deviceSuccess)
        await s.model.submitCode(" 123456 ")
        #expect(s.model.step == .finished(AccountID(rawValue: "u1")))
        for session in s.environment.sessions { await session.stop() }
    }

    @Test func expiredChallengeStartsAgainAtThePassword() async {
        let s = setup()
        s.auth.respond("POST", "/api/auth/device", status: 200, body: #"{"ok":true,"mfaRequired":true,"challengeToken":"c1"}"#)
        await reachCredentials(s)
        await s.model.submitCredentials(email: "jure@example.com", password: "x")
        s.auth.respond("POST", "/api/auth/device", status: 401, body: #"{"error":"This sign-in attempt has expired. Start again."}"#)
        await s.model.submitCode("123456")
        #expect(s.model.problem == .challengeExpired)
        #expect(s.model.step == .credentials(server: URL(string: "https://mail.example.test")!))
    }

    // MARK: Passkey only and app password

    @Test func passkeyOnlyAccountMovesToTheAppPasswordStep() async throws {
        let s = setup()
        s.auth.respond(
            "POST", "/api/auth/device", status: 403, body: #"{"error":"This account requires a passkey. Create an app password."}"#)
        s.auth.respond("GET", "/jmap/session", status: 200, body: #"{"username":"jure@example.com"}"#)
        s.http.json("GET", "/api/v1/me", profileJSON(keyKind: "legacy", scopes: ["jmap"]))
        await reachCredentials(s)
        await s.model.submitCredentials(email: "jure@example.com", password: "x")
        #expect(s.model.step == .appPassword(server: URL(string: "https://mail.example.test")!))
        #expect(s.model.isPasskeyOnly && s.model.problem == .passkeyOnly)

        await s.model.submitAppPassword("  app-pass-1  ")
        #expect(s.model.step == .finished(AccountID(rawValue: "u1")))
        let row = try #require(s.model.accounts.first)
        #expect(row.keyKind == .legacy && row.features.isMailOnly)
        #expect(try s.credentials.load(for: row.id)?.key == "app-pass-1")
        for session in s.environment.sessions { await session.stop() }
    }

    @Test func userCanChooseTheAppPasswordWay() async {
        let s = setup()
        await reachCredentials(s)
        s.model.chooseAppPassword()
        #expect(s.model.step == .appPassword(server: URL(string: "https://mail.example.test")!))
        #expect(!s.model.isPasskeyOnly)
    }

    @Test func badAppPasswordAndMissingScopeAreShown() async {
        let s = setup()
        await reachCredentials(s)
        s.model.chooseAppPassword()
        s.auth.respond("GET", "/jmap/session", status: 401)
        await s.model.submitAppPassword("wrong")
        #expect(s.model.problem == .invalidCredentials)
        s.auth.respond("GET", "/jmap/session", status: 403)
        await s.model.submitAppPassword("noscope")
        #expect(s.model.problem == .missingJmapScope)
    }

    @Test func serverRefusingTheKeyAfterLoginStoresNothing() async throws {
        let s = setup()
        s.auth.respond("POST", "/api/auth/device", status: 200, body: deviceSuccess)
        s.http.fail("GET", "/api/v1/me", .unauthorized(body: Data()))
        await reachCredentials(s)
        await s.model.submitCredentials(email: "jure@example.com", password: "x")
        #expect(s.model.problem == .invalidCredentials)
        #expect(try s.credentials.load(for: AccountID(rawValue: "u1")) == nil)
        #expect(s.model.accounts.isEmpty)

        s.http.fail("GET", "/api/v1/me", .server(status: 503, body: Data()))
        await s.model.submitCredentials(email: "jure@example.com", password: "x")
        #expect(s.model.problem == .profileUnavailable(.failed("HTTP 503")))
    }

    /// A server without the app routes answers `GET /api/v1/me` with 404. That is not a missing message: the server has no
    /// app interface (seen on a real server, 30.11.2026), and nothing is stored.
    @Test func aServerWithoutTheAppInterfaceSaysSo() async throws {
        let s = setup()
        s.auth.respond("POST", "/api/auth/device", status: 200, body: deviceSuccess)
        s.http.fail("GET", "/api/v1/me", .notFound(body: Data()))
        await reachCredentials(s)
        await s.model.submitCredentials(email: "jure@example.com", password: "x")
        #expect(s.model.problem == .serverWithoutAppInterface)
        #expect(try s.credentials.load(for: AccountID(rawValue: "u1")) == nil)
        #expect(s.model.accounts.isEmpty)
    }

    // MARK: Rate limit

    @Test func rateLimitCountsDownAndBlocksSubmitting() async throws {
        let s = setup()
        s.auth.respond("POST", "/api/auth/device", status: 429, headers: ["Retry-After": "2"], body: #"{"error":"Too many"}"#)
        await reachCredentials(s)
        await s.model.submitCredentials(email: "jure@example.com", password: "x")
        #expect(s.model.problem == .rateLimited(retrySeconds: 2))
        #expect(s.model.retryCountdown == 2)
        #expect(!s.model.canSubmit)

        // Refused while waiting: no second request goes out.
        await s.model.submitCredentials(email: "jure@example.com", password: "x")
        #expect(s.auth.requests("POST", "/api/auth/device").count == 1)

        s.ticks.yield()
        #expect(try await eventually { s.model.retryCountdown == 1 })
        s.ticks.yield()
        #expect(try await eventually { s.model.retryCountdown == nil })
        #expect(s.model.canSubmit)
    }

    @Test func rateLimitWithoutRetryAfterUsesADefault() async {
        let s = setup()
        s.auth.respond("POST", "/api/auth/device", status: 429)
        await reachCredentials(s)
        await s.model.submitCredentials(email: "jure@example.com", password: "x")
        #expect(s.model.problem == .rateLimited(retrySeconds: OnboardingProblem.defaultRetrySeconds))
        s.model.cancelOnboarding()
        #expect(s.model.retryCountdown == nil && s.model.step == .server && s.model.problem == nil)
    }

    @Test func everyAuthErrorHasAProblem() {
        let cases: [(AuthError, OnboardingProblem)] = [
            (.invalidServerAddress, .invalidServerAddress), (.insecureServer, .insecureServer),
            (.invalidCredentials, .invalidCredentials), (.codeMismatch, .codeMismatch),
            (.challengeExpired, .challengeExpired), (.accountDisabled, .accountDisabled), (.passkeyOnly, .passkeyOnly),
            (.missingJmapScope, .missingJmapScope), (.rateLimited(retryAfter: .seconds(9)), .rateLimited(retrySeconds: 9)),
            (.invalidRequest, .invalidRequest), (.server(status: 502), .server(status: 502)),
            (.unexpectedResponse(status: 302), .unexpectedResponse(status: 302)), (.malformedResponse, .malformedResponse),
            (.responseTooLarge, .invalidRequest), (.transport(.timedOut), .unreachable(.timedOut)),
        ]
        for (error, problem) in cases { #expect(OnboardingProblem(error) == problem) }
    }

    // MARK: Accounts

    @Test func removingAnAccountSignsItOut() async {
        let s = setup()
        s.auth.respond("POST", "/api/auth/device", status: 200, body: deviceSuccess)
        await reachCredentials(s)
        await s.model.submitCredentials(email: "jure@example.com", password: "x")
        let id = AccountID(rawValue: "u1")
        #expect(s.model.accounts.count == 1)

        let outcome = await s.model.remove(id)

        #expect(outcome == .revokedOnServer)
        #expect(s.model.lastSignOut == .revokedOnServer)
        #expect(s.model.accounts.isEmpty)
    }

    @Test func deviceNameCanBeChangedBeforeSigningIn() async throws {
        let s = setup()
        s.auth.respond("POST", "/api/auth/device", status: 200, body: deviceSuccess)
        await reachCredentials(s)
        s.model.deviceName = "Jure's Studio"
        await s.model.submitCredentials(email: "jure@example.com", password: "x")
        let body = try #require(s.auth.requests("POST", "/api/auth/device").first?.body)
        #expect(String(decoding: body, as: UTF8.self).contains("\"deviceName\":\"Jure's Studio\""))
        for session in s.environment.sessions { await session.stop() }
    }

    @Test func theSignOutNoticeSurvivesTheLastAccountAndClearsWhenOnboardingBegins() async {
        let s = setup()
        s.auth.respond("POST", "/api/auth/device", status: 200, body: deviceSuccess)
        await reachCredentials(s)
        await s.model.submitCredentials(email: "jure@example.com", password: "x")
        await s.model.remove(AccountID(rawValue: "u1"))
        #expect(s.model.accounts.isEmpty)
        #expect(s.model.lastSignOut == .revokedOnServer)

        s.model.beginAddAccount()
        #expect(s.model.lastSignOut == nil)
    }

    @Test func rowsShowWhetherTheAccountNeedsASignIn() async {
        let s = setup()
        s.auth.respond("POST", "/api/auth/device", status: 200, body: deviceSuccess)
        await reachCredentials(s)
        await s.model.submitCredentials(email: "jure@example.com", password: "x")
        #expect(s.model.accounts.first?.needsSignIn == false)
        s.http.fail("GET", "/api/v1/me", .unauthorized(body: Data()))
        await s.environment.sessions.first?.refreshProfile()
        #expect(s.model.accounts.first?.needsSignIn == true)
        for session in s.environment.sessions { await session.stop() }
    }
}
