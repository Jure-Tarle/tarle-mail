import Foundation
import Synchronization
import Testing
import TMModel
import TMNetworking
@testable import TMAuth

struct SignOutTests {
    private let account = AccountID(rawValue: "user_1")

    private func credential(_ kind: KeyKind, server: StubServer) -> AccountCredential {
        AccountCredential(
            key: "ep_key", keyId: kind == .device ? "key_1" : nil, keyKind: kind, email: "me@example.com",
            scopes: kind == .device ? ["jmap", "settings"] : ["jmap"], sessionURL: server.url.appending(path: "jmap/session"))
    }

    // MARK: AC4

    @Test func deviceKeyIsRevokedOnTheServerThenDeletedLocally() async throws {
        let events = Mutex<[String]>([])
        let server = StubServer { request in
            events.withLock { $0.append("server \(request.method) \(request.path)") }
            return .response(status: 200, body: jsonData(["ok": true]))
        }
        let spy = SpyCredentialStore()
        try spy.save(credential(.device, server: server), for: account)
        let signOut = SignOut(client: server.client, store: spy) { _ in events.withLock { $0.append("push") } }

        #expect(try await signOut.signOut(account: account) == .revokedOnServer)

        let request = try #require(server.requests.first)
        #expect(request.method == "DELETE")
        #expect(request.path == "/api/auth/device")
        #expect(request.header("Authorization") == "Bearer ep_key")
        #expect(try spy.load(for: account) == nil)
        #expect(spy.deletes == [account])
        // The push registration is removed while the key still works.
        #expect(events.withLock { $0 } == ["push", "server DELETE /api/auth/device"])
    }

    @Test func appPasswordMakesNoServerCallAndHintsAtTheWebApp() async throws {
        let server = StubServer { _ in .response(status: 200) }
        let spy = SpyCredentialStore()
        try spy.save(credential(.legacy, server: server), for: account)
        let pushed = Mutex(0)
        let signOut = SignOut(client: server.client, store: spy) { credential in
            #expect(credential.keyKind == .legacy)
            pushed.withLock { $0 += 1 }
        }

        #expect(try await signOut.signOut(account: account) == .revokeAppPasswordInWeb)

        #expect(server.requests.isEmpty)
        #expect(pushed.withLock { $0 } == 1)
        #expect(try spy.load(for: account) == nil)
    }

    @Test func alreadyRevokedDeviceKeyStillSignsOut() async throws {
        let server = StubServer { _ in .response(status: 401, body: jsonData(["error": "Unauthorized"])) }
        let store = InMemoryCredentialStore()
        try store.save(credential(.device, server: server), for: account)
        #expect(try await SignOut(client: server.client, store: store).signOut(account: account) == .keyAlreadyInvalid)
        #expect(try store.load(for: account) == nil)
    }

    @Test func serverFailureStillDeletesLocallyAndIsReported() async throws {
        let server = StubServer { _ in .response(status: 500) }
        let store = InMemoryCredentialStore()
        try store.save(credential(.device, server: server), for: account)
        let outcome = try await SignOut(client: server.client, store: store).signOut(account: account)
        #expect(outcome == .serverRevokeFailed(.server(status: 500, body: Data())))
        #expect(try store.load(for: account) == nil)
    }

    @Test func unreachableServerStillDeletesLocally() async throws {
        let server = StubServer { _ in .failure(.notConnectedToInternet) }
        let store = InMemoryCredentialStore()
        try store.save(credential(.device, server: server), for: account)
        let outcome = try await SignOut(client: server.client, store: store).signOut(account: account)
        #expect(outcome == .serverRevokeFailed(.transport(.notConnectedToInternet)))
        #expect(try store.load(for: account) == nil)
    }

    @Test func missingCredentialIsANoOp() async throws {
        let server = StubServer { _ in .response(status: 200) }
        let outcome = try await SignOut(client: server.client, store: InMemoryCredentialStore()).signOut(account: account)
        #expect(outcome == .noCredential)
        #expect(server.requests.isEmpty)
    }
}
