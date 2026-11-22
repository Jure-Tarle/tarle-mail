import Foundation
import Testing
import TMModel
import TMNetworking
@testable import TMAuth

struct MeClientTests {
    private let credentialPath = "jmap/session"

    private func credential(for server: StubServer) -> AccountCredential {
        AccountCredential(
            key: "ep_key", keyId: "key_1", keyKind: .device, email: "me@example.com", scopes: ["jmap"],
            sessionURL: server.url.appending(path: credentialPath))
    }

    // MARK: AC5

    @Test func decodesAdminProfileWithMailboxList() async throws {
        let mailboxes: [[String: Any]] = [
            ["id": "mb_1", "address": "me@example.com", "displayName": NSNull(), "type": "personal", "permission": "full_access", "isPrimary": true],
            ["id": "mb_2", "address": "support@example.com", "displayName": "Support", "type": "shared", "permission": "send_on_behalf", "isPrimary": false],
        ]
        let body = meJSON(role: "admin", scopes: ["jmap", "settings", "drive"], mailboxes: mailboxes)
        let server = StubServer { _ in .response(status: 200, body: body) }
        let profile = try await MeClient(client: server.client).fetch(using: credential(for: server))

        #expect(profile.id == "user_1")
        #expect(profile.email == "me@example.com")
        #expect(profile.name == "Me")
        #expect(profile.role == .admin)
        #expect(profile.isPrimaryAdmin)
        #expect(profile.canManageUsers)
        #expect(!profile.canManageDomains)
        #expect(profile.driveEnabled)
        #expect(!profile.requireSecondFactor)
        #expect(profile.totpEnabled)
        #expect(profile.timeZone == "Europe/Berlin")
        #expect(profile.scopes == ["jmap", "settings", "drive"])
        #expect(profile.keyKind == .device)
        #expect(profile.attachmentPolicy == MeProfile.AttachmentPolicy(maxMb: 25, cloudThresholdBytes: 3_000_000))
        #expect(profile.mailboxes == [
            AccessibleMailbox(id: "mb_1", displayName: nil, permission: .fullAccess, type: .personal, isPrimary: true),
            AccessibleMailbox(id: "mb_2", displayName: "Support", permission: .sendOnBehalf, type: .shared, isPrimary: false),
        ])
        #expect(profile.mailboxes[1].permission.canSend)
        #expect(!profile.mailboxes[1].permission.canSendAs)
        #expect(profile.mailboxAddresses == ["mb_1": "me@example.com", "mb_2": "support@example.com"])

        let request = try #require(server.requests.first)
        #expect(request.method == "GET")
        #expect(request.path == "/api/v1/me")
        #expect(request.header("Authorization") == "Bearer ep_key")
    }

    @Test func decodesLegacyKeyWithNullableFieldsMissing() async throws {
        var object = try #require(JSONSerialization.jsonObject(with: meJSON(keyKind: "legacy", scopes: ["jmap"])) as? [String: Any])
        object["name"] = NSNull()
        object["timeZone"] = NSNull()
        let body = jsonData(object)
        let server = StubServer { _ in .response(status: 200, body: body) }
        let profile = try await MeClient(client: server.client).fetch(using: credential(for: server))
        #expect(profile.keyKind == .legacy)
        #expect(profile.role == .user)
        #expect(profile.name == nil)
        #expect(profile.timeZone == nil)
    }

    @Test func unsupportedKeyKindIsADecodingError() async {
        let server = StubServer { _ in .response(status: 200, body: meJSON(keyKind: "mcp")) }
        await #expect {
            try await MeClient(client: server.client).fetch(using: credential(for: server))
        } throws: { error in
            if case HTTPError.decoding = error { true } else { false }
        }
    }

    @Test func revokedKeyIsUnauthorized() async {
        let server = StubServer { _ in .response(status: 401) }
        await #expect(throws: HTTPError.unauthorized(body: Data())) {
            try await MeClient(client: server.client).fetch(using: credential(for: server))
        }
    }

    @Test func accountSignInBuildsAccountFromTheProfile() async throws {
        let server = StubServer { _ in .response(status: 200, body: meJSON(role: "admin", scopes: ["jmap", "drive"])) }
        let store = InMemoryCredentialStore()
        let signedIn = try await AccountSignIn(client: server.client, store: store).finish(credential(for: server))
        #expect(signedIn.account == Account(
            id: AccountID(rawValue: "user_1"), serverURL: server.url, email: "me@example.com", displayName: "Me",
            keyKind: .device, scopes: ["jmap", "drive"]))
        #expect(try store.load(for: signedIn.account.id)?.key == "ep_key")
    }
}
