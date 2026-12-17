import Foundation
import Synchronization
import Testing
import TMModel
import TMNetworking
@testable import TMAuth

private func deviceSuccess(sessionUrl: String, scopes: [String] = ["jmap", "settings"]) -> Data {
    jsonData(["ok": true, "key": "ep_secret_key", "keyId": "key_1", "email": "me@example.com", "scopes": scopes, "sessionUrl": sessionUrl])
}

private func errorBody(_ message: String) -> Data { jsonData(["error": message]) }

struct DeviceLoginTests {
    private func begin(_ result: StubResult) async -> Result<DeviceLoginResult, any Error> {
        let server = StubServer { _ in result }
        do {
            return .success(try await DeviceLogin(serverURL: server.url, transport: server.transport)
                .begin(email: "me@example.com", password: "hunter2", deviceName: "My Mac"))
        } catch {
            return .failure(error)
        }
    }

    private func failure(_ result: StubResult) async -> AuthError? {
        if case .failure(let error) = await begin(result) { return error as? AuthError }
        return nil
    }

    // MARK: AC1 success and MFA

    @Test func successReturnsDeviceCredential() async throws {
        let server = StubServer { request in
            .response(status: 200, body: deviceSuccess(sessionUrl: "https://\(request.request.url!.host()!)/jmap/session"))
        }
        let result = try await DeviceLogin(serverURL: server.url, transport: server.transport)
            .begin(email: "me@example.com", password: "hunter2", deviceName: "My Mac")
        let expected = AccountCredential(
            key: "ep_secret_key", keyId: "key_1", keyKind: .device, email: "me@example.com",
            scopes: ["jmap", "settings"], sessionURL: URL(string: "https://\(server.host)/jmap/session")!)
        #expect(result == .signedIn(expected))

        let request = try #require(server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/auth/device")
        #expect(request.header("Content-Type") == "application/json")
        #expect(request.header("Authorization") == nil)
        let body = try #require(request.bodyJSON)
        #expect(body["email"] as? String == "me@example.com")
        #expect(body["password"] as? String == "hunter2")
        #expect(body["deviceName"] as? String == "My Mac")
        #expect(body["scopes"] as? [String] == ["mail:extras", "settings", "contacts", "drive", "agent"])
    }

    @Test func mfaRequiredReturnsChallenge() async throws {
        let result = await begin(.response(status: 200, body: jsonData(["ok": true, "mfaRequired": true, "challengeToken": "challenge-123"])))
        #expect(try result.get() == .mfaRequired(challengeToken: "challenge-123"))
    }

    @Test func completeResendsScopesAndFinishes() async throws {
        let server = StubServer { request in
            .response(status: 200, body: deviceSuccess(sessionUrl: "https://\(request.request.url!.host()!)/jmap/session"))
        }
        let result = try await DeviceLogin(serverURL: server.url, transport: server.transport)
            .complete(challengeToken: "challenge-123", code: "123456", deviceName: "My Mac", scopes: ["settings"])
        guard case .signedIn(let credential) = result else { Issue.record("expected signedIn"); return }
        #expect(credential.keyKind == .device)
        let body = try #require(server.requests.first?.bodyJSON)
        #expect(body["challengeToken"] as? String == "challenge-123")
        #expect(body["code"] as? String == "123456")
        #expect(body["deviceName"] as? String == "My Mac")
        #expect(body["scopes"] as? [String] == ["settings"])
        #expect(body["password"] == nil)
    }

    @Test func oldServerWithoutScopesFieldMeansJmapOnly() async throws {
        let body = jsonData(["ok": true, "key": "k", "keyId": "id", "email": "a@b.c", "sessionUrl": "https://s.example/jmap/session"])
        guard case .signedIn(let credential) = try await begin(.response(status: 200, body: body)).get() else {
            Issue.record("expected signedIn"); return
        }
        #expect(credential.scopes == ["jmap"])
    }

    // MARK: AC1 error branches

    @Test func wrongPasswordIs401InvalidCredentials() async {
        #expect(await failure(.response(status: 401, body: errorBody("Invalid credentials"))) == .invalidCredentials)
    }

    @Test func wrongCodeIsCodeMismatch() async {
        let server = StubServer { _ in .response(status: 401, body: errorBody("That code did not match")) }
        await #expect(throws: AuthError.codeMismatch) {
            try await DeviceLogin(serverURL: server.url, transport: server.transport)
                .complete(challengeToken: "challenge-123", code: "000000", deviceName: "My Mac")
        }
    }

    @Test func expiredChallengeIsChallengeExpired() async {
        let server = StubServer { _ in .response(status: 401, body: errorBody("This sign-in attempt has expired. Start again.")) }
        await #expect(throws: AuthError.challengeExpired) {
            try await DeviceLogin(serverURL: server.url, transport: server.transport)
                .complete(challengeToken: "challenge-123", code: "123456", deviceName: "My Mac")
        }
    }

    @Test func disabledAccountIs403Disabled() async {
        #expect(await failure(.response(status: 403, body: errorBody("Account disabled"))) == .accountDisabled)
    }

    @Test func passkeyOnlyIs403Passkey() async {
        let message = "This account requires a passkey. Create an app password in the web app instead."
        #expect(await failure(.response(status: 403, body: errorBody(message))) == .passkeyOnly)
    }

    @Test func rateLimitCarriesRetryAfter() async {
        let body = errorBody("Too many sign-in attempts. Try again shortly.")
        #expect(await failure(.response(status: 429, headers: ["Retry-After": "60"], body: body)) == .rateLimited(retryAfter: .seconds(60)))
        #expect(await failure(.response(status: 429, body: body)) == .rateLimited(retryAfter: nil))
    }

    @Test func otherStatusesMapToTheirOwnCases() async {
        #expect(await failure(.response(status: 400, body: errorBody("Invalid sign-in request"))) == .invalidRequest)
        #expect(await failure(.response(status: 413, body: errorBody("Invalid sign-in request"))) == .invalidRequest)
        #expect(await failure(.response(status: 502)) == .server(status: 502))
        // An access proxy answering with its own HTML page, or redirecting to its login.
        #expect(await failure(.response(status: 403, body: Data("<html>Access denied</html>".utf8))) == .unexpectedResponse(status: 403))
        #expect(await failure(.redirect(status: 302, location: "https://access.example/login")) == .unexpectedResponse(status: 302))
    }

    @Test func transportFailureIsReported() async {
        #expect(await failure(.failure(.notConnectedToInternet)) == .transport(.notConnectedToInternet))
    }

    @Test func successWithoutKeyIsMalformed() async {
        #expect(await failure(.response(status: 200, body: jsonData(["ok": true]))) == .malformedResponse)
        #expect(await failure(.response(status: 200, body: Data("<html>".utf8))) == .malformedResponse)
    }

    // MARK: https rule

    @Test func plainHttpServerIsRefusedBeforeSendingThePassword() async {
        let server = StubServer { _ in .response(status: 200) }
        await #expect(throws: AuthError.insecureServer) {
            try await DeviceLogin(serverURL: URL(string: "http://\(server.host)")!, transport: server.transport)
                .begin(email: "me@example.com", password: "hunter2", deviceName: "My Mac")
        }
        #expect(server.requests.isEmpty)
    }

    @Test func plainHttpSessionURLInTheAnswerIsRefused() async {
        let body = deviceSuccess(sessionUrl: "http://evil.example/jmap/session")
        #expect(await failure(.response(status: 200, body: body)) == .insecureServer)
    }
}

/// CredentialStore that records everything handed to it.
final class SpyCredentialStore: CredentialStore {
    private let state = Mutex<(saves: [(AccountID, AccountCredential)], deletes: [AccountID], items: [AccountID: AccountCredential])>(([], [], [:]))

    var saves: [(AccountID, AccountCredential)] { state.withLock { $0.saves } }
    var deletes: [AccountID] { state.withLock { $0.deletes } }

    func save(_ credential: AccountCredential, for account: AccountID) throws {
        state.withLock {
            $0.saves.append((account, credential))
            $0.items[account] = credential
        }
    }

    func load(for account: AccountID) throws -> AccountCredential? { state.withLock { $0.items[account] } }

    func delete(for account: AccountID) throws {
        state.withLock {
            $0.deletes.append(account)
            $0.items[account] = nil
        }
    }
}

func meJSON(
    id: String = "user_1", role: String = "user", keyKind: String = "device", scopes: [String] = ["jmap", "settings"],
    mailboxes: [[String: Any]]? = nil
) -> Data {
    jsonData([
        "id": id, "email": "me@example.com", "name": "Me", "role": role,
        "isPrimaryAdmin": role == "admin", "canManageUsers": role == "admin", "canManageDomains": false,
        "driveEnabled": true, "requireSecondFactor": false, "totpEnabled": true, "timeZone": "Europe/Berlin",
        "scopes": scopes, "keyKind": keyKind,
        "attachmentPolicy": ["maxMb": 25, "cloudThresholdBytes": 3_000_000],
        "mailboxes": mailboxes ?? [
            ["id": "mb_1", "address": "me@example.com", "displayName": NSNull(), "type": "personal", "permission": "full_access", "isPrimary": true]
        ],
    ] as [String: Any])
}

struct SignInStorageTests {
    // MARK: AC2 secrets only in the store, once, never the password

    @Test func passwordIsNeverStoredAndTheKeyIsStoredOnce() async throws {
        let password = "correct horse battery staple"
        let server = StubServer { request in
            switch request.path {
            case "/api/auth/device":
                .response(status: 200, body: deviceSuccess(sessionUrl: "https://\(request.request.url!.host()!)/jmap/session"))
            case "/api/v1/me":
                .response(status: 200, body: meJSON())
            default:
                .response(status: 404)
            }
        }
        let spy = SpyCredentialStore()
        let login = DeviceLogin(serverURL: server.url, transport: server.transport)

        guard case .signedIn(let credential) = try await login.begin(email: "me@example.com", password: password, deviceName: "My Mac") else {
            Issue.record("expected signedIn"); return
        }
        let signedIn = try await AccountSignIn(client: server.client, store: spy).finish(credential)

        #expect(spy.saves.count == 1)
        let (account, saved) = try #require(spy.saves.first)
        #expect(account == AccountID(rawValue: "user_1"))
        #expect(saved.key == "ep_secret_key")
        #expect(signedIn.account.id == account)
        #expect(signedIn.account.keyKind == .device)

        // Everything that reached the store, as the keychain would persist it.
        let persisted = try String(decoding: JSONEncoder().encode(saved), as: UTF8.self)
        #expect(!persisted.contains(password))
        #expect(persisted.contains("ep_secret_key"))
        #expect(!"\(saved)".contains("ep_secret_key"))
        // The password went out exactly once, in the login body, never in a header or URL.
        for request in server.requests {
            let url = request.request.url?.absoluteString ?? ""
            let headers = (request.request.allHTTPHeaderFields ?? [:]).values.joined(separator: "\n")
            #expect(!url.contains(password))
            #expect(!headers.contains(password))
        }
        let bodies = server.requests.map { String(decoding: $0.body ?? Data(), as: UTF8.self) }
        #expect(bodies.filter { $0.contains(password) }.count == 1)
    }

    @Test func nothingIsStoredWhenTheServerRejectsTheKey() async throws {
        let server = StubServer { _ in .response(status: 401, body: jsonData(["error": "Unauthorized"])) }
        let spy = SpyCredentialStore()
        let credential = AccountCredential(
            key: "ep_bad", keyId: nil, keyKind: .legacy, email: "me@example.com", scopes: ["jmap"],
            sessionURL: server.url.appending(path: "jmap/session"))
        await #expect(throws: HTTPError.unauthorized(body: jsonData(["error": "Unauthorized"]))) {
            try await AccountSignIn(client: server.client, store: spy).finish(credential)
        }
        #expect(spy.saves.isEmpty)
    }
}
