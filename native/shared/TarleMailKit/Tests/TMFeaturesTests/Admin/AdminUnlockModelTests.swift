import Foundation
import Testing
import TMAuth
import TMModel
import TMNetworking
import TMServerAPI
@testable import TMFeatures

@MainActor
struct AdminUnlockModelTests {
    private func body(_ text: String) -> Data { Data(text.utf8) }

    // MARK: Availability

    @Test func adminWithDeviceKeyAndTotpCanUnlock() async throws {
        let f = try await AdminFixture.make()
        let model = AdminUnlockModel(context: f.context)
        #expect(model.unavailable == nil && model.state == .locked && model.webAction == nil)
    }

    @Test func unavailableReasonsAreNamed() async throws {
        let cases: [(profile: String?, key: KeyKind, reason: AdminUnlockModel.Unavailable)] = [
            (nil, .legacy, .appPasswordKey),
            (adminProfileJSON(keyKind: "legacy"), .device, .appPasswordKey),
            (nil, .device, .profileUnknown),
            (adminProfileJSON(role: "user", primary: false), .device, .notAdmin),
            (adminProfileJSON(primary: false), .device, .noAdminScopes),
            (adminProfileJSON(totp: false), .device, .totpRequired),
        ]
        for (profile, key, reason) in cases {
            let f = try await AdminFixture.make(profile: profile, keyKind: key)
            let model = AdminUnlockModel(context: f.context)
            #expect(model.unavailable == reason && model.state == .unavailable(reason))
            #expect(await model.unlock(password: "pw", code: "123456") == false)
            #expect(f.http.requests("POST", adminSessionPath).isEmpty)
        }
    }

    @Test func accountWithoutTotpIsPointedToTheWebAdministration() async throws {
        let f = try await AdminFixture.make(profile: adminProfileJSON(totp: false))
        let model = AdminUnlockModel(context: f.context)
        #expect(model.webAction == .administration)
        #expect(model.context.webURL(.administration).absoluteString == "https://mail.example.test/admin")
    }

    @Test func delegatedAdminWithUserRightsMayUnlock() async throws {
        let f = try await AdminFixture.make(profile: adminProfileJSON(primary: false, canManageUsers: true))
        #expect(AdminUnlockModel(context: f.context).unavailable == nil)
    }

    // MARK: Unlock

    @Test func unlockStoresTheTokenAndShowsScopesAndExpiry() async throws {
        let f = try await AdminFixture.make()
        f.http.json("POST", adminSessionPath, adminSessionJSON(scopes: ["admin:users"]))
        let model = AdminUnlockModel(context: f.context)
        #expect(await model.unlock(password: "pw", code: " 123456 "))
        #expect(model.state == .unlocked && model.scopes == ["admin:users"] && model.problem == nil)
        #expect(model.sections == [.users, .mailboxes])
        let sent = try jsonBody(try #require(f.http.requests("POST", adminSessionPath).last))
        #expect(sent["password"] as? String == "pw" && sent["code"] as? String == "123456")
        // 12 hours from the clock's start.
        #expect(abs(try #require(model.remaining()) - 12 * 3600) < 0.01)
        f.clock.advance(by: 3600)
        #expect(abs(try #require(model.remaining()) - 11 * 3600) < 0.01)
        #expect(model.remaining(at: f.clock.now.addingTimeInterval(11 * 3600 + 5)) == 0)

        // The token goes out on admin routes only.
        f.http.json("GET", "\(adminBase)/accounts", accountListJSON([]))
        _ = try await f.context.api.adminUsers.accounts()
        #expect(f.tokenOf(try #require(f.http.requests("GET", "\(adminBase)/accounts").last)) == adminToken)
    }

    @Test func sectionsFollowTheScopes() async throws {
        let f = try await AdminFixture.unlocked(scopes: ["admin:domains"])
        #expect(f.context.sections == [.domains, .routing])
        let all = try await AdminFixture.unlocked()
        #expect(all.context.sections == [.users, .mailboxes, .domains, .routing, .system])
    }

    @Test func missingInputIsRefusedBeforeAnyRequest() async throws {
        let f = try await AdminFixture.make()
        let model = AdminUnlockModel(context: f.context)
        #expect(await model.unlock(password: "", code: "123456") == false)
        #expect(model.problem == .invalid("Enter your password and a code."))
        #expect(await model.unlock(password: "pw", code: "  ") == false)
        #expect(f.http.requests("POST", adminSessionPath).isEmpty)
    }

    @Test func wrongPasswordAndWrongCodeKeepTheSheetOpen() async throws {
        let f = try await AdminFixture.make()
        let model = AdminUnlockModel(context: f.context)
        f.http.fail("POST", adminSessionPath, .client(status: 400, body: body(#"{"error":"password_incorrect"}"#)))
        #expect(await model.unlock(password: "bad", code: "123456") == false)
        #expect(model.problem == .session(.passwordIncorrect) && model.state == .locked)
        f.http.fail("POST", adminSessionPath, .unauthorized(body: body(#"{"error":"code_mismatch"}"#)))
        #expect(await model.unlock(password: "pw", code: "000000") == false)
        #expect(model.problem == .session(.codeMismatch) && model.state == .locked)
    }

    @Test func serverSideRefusalsMoveTheAreaToUnavailable() async throws {
        let f = try await AdminFixture.make()
        let model = AdminUnlockModel(context: f.context)
        f.http.fail("POST", adminSessionPath, .forbidden(body: body(#"{"error":"totp_required"}"#)))
        #expect(await model.unlock(password: "pw", code: "123456") == false)
        #expect(model.state == .unavailable(.totpRequired) && model.webAction == .administration)

        let other = try await AdminFixture.make()
        let passkey = AdminUnlockModel(context: other.context)
        other.http.fail("POST", adminSessionPath, .forbidden(body: body(#"{"error":"passkey_only"}"#)))
        #expect(await passkey.unlock(password: "pw", code: "123456") == false)
        #expect(passkey.state == .unavailable(.passkeyOnly) && passkey.webAction == .administration)
    }

    @Test func rateLimitCountsDownBeforeTheNextTry() async throws {
        let f = try await AdminFixture.make()
        let model = AdminUnlockModel(context: f.context)
        f.http.fail("POST", adminSessionPath, .rateLimited(retryAfter: .seconds(60)))
        #expect(await model.unlock(password: "pw", code: "123456") == false)
        #expect(model.problem == .session(.rateLimited(retryAfter: .seconds(60))))
        #expect(model.retryRemaining() == 60)
        // While the countdown runs nothing is sent.
        f.clock.advance(by: 20)
        #expect(model.retryRemaining() == 40)
        #expect(await model.unlock(password: "pw", code: "123456") == false)
        #expect(f.http.requests("POST", adminSessionPath).count == 1)
        // After it, the unlock goes out again.
        f.clock.advance(by: 41)
        #expect(model.retryRemaining() == nil)
        f.http.json("POST", adminSessionPath, adminSessionJSON())
        #expect(await model.unlock(password: "pw", code: "123456"))
        #expect(model.retryAt == nil && f.http.requests("POST", adminSessionPath).count == 2)
    }

    @Test func rateLimitWithoutHeaderUsesADefault() async throws {
        let f = try await AdminFixture.make()
        let model = AdminUnlockModel(context: f.context)
        f.http.fail("POST", adminSessionPath, .rateLimited(retryAfter: nil))
        #expect(await model.unlock(password: "pw", code: "123456") == false)
        #expect(model.retryRemaining() == AdminUnlockModel.defaultRetry)
    }

    // MARK: Expiry, lock and relock

    @Test func expiryRelocksTheAdministration() async throws {
        let f = try await AdminFixture.unlocked()
        let model = AdminUnlockModel(context: f.context)
        #expect(model.state == .unlocked && model.checkExpiry() == false)
        f.clock.advance(by: 12 * 3600 - 1)
        #expect(model.checkExpiry() == false && model.state == .unlocked)
        f.clock.advance(by: 1)
        #expect(model.checkExpiry())
        #expect(model.state == .relocked && model.remaining() == nil && model.scopes.isEmpty && model.sections.isEmpty)
    }

    @Test func watchingExpiryRelocksWhenTheTimeIsUp() async throws {
        let f = try await AdminFixture.unlocked()
        let model = AdminUnlockModel(context: f.context)
        // The fixture's sleep returns at once, so the clock is moved first.
        f.clock.advance(by: 12 * 3600)
        await model.watchExpiry()
        #expect(model.state == .relocked)
        // Nothing to watch while locked.
        await model.watchExpiry()
    }

    @Test func anExpiredTokenIsNeverSentAndRelocks() async throws {
        let f = try await AdminFixture.unlocked()
        let users = UsersAdminModel(context: f.context)
        f.http.json("GET", "\(adminBase)/accounts", accountListJSON([]))
        f.clock.advance(by: 13 * 3600)
        await users.load()
        #expect(users.state == .failed(.relocked))
        #expect(f.http.requests("GET", "\(adminBase)/accounts").isEmpty)
        #expect(AdminUnlockModel(context: f.context).state == .relocked)
    }

    @Test func aRejectedTokenAnywhereRelocksEveryModel() async throws {
        let f = try await AdminFixture.unlocked()
        let unlock = AdminUnlockModel(context: f.context)
        let domains = DomainsAdminModel(context: f.context)
        f.http.fail("GET", "\(adminBase)/domains", .forbidden(body: body(#"{"error":"Invalid admin token"}"#)))
        await domains.load()
        #expect(domains.state == .failed(.relocked))
        #expect(unlock.state == .relocked)
        // Unlocking again clears it.
        f.http.json("POST", adminSessionPath, adminSessionJSON())
        #expect(await unlock.unlock(password: "pw", code: "123456"))
        #expect(unlock.state == .unlocked)
    }

    @Test func lockDiscardsTheTokenHereAndOnTheServer() async throws {
        let f = try await AdminFixture.unlocked()
        let model = AdminUnlockModel(context: f.context)
        f.http.json("DELETE", adminSessionPath, #"{"ok":true}"#)
        await model.lock()
        #expect(model.state == .locked && model.scopes.isEmpty)
        let delete = try #require(f.http.requests("DELETE", adminSessionPath).last)
        #expect(f.tokenOf(delete) == adminToken)
        f.http.json("GET", "\(adminBase)/accounts", accountListJSON([]))
        let users = UsersAdminModel(context: f.context)
        await users.load()
        #expect(users.state == .failed(.relocked) && f.http.requests("GET", "\(adminBase)/accounts").isEmpty)
    }

    @Test func lockWorksOfflineToo() async throws {
        let f = try await AdminFixture.unlocked()
        let model = AdminUnlockModel(context: f.context)
        f.http.fail("DELETE", adminSessionPath, .transport(.notConnectedToInternet))
        await model.lock()
        #expect(model.state == .locked)
    }

    // MARK: Web only

    @Test func webOnlyActionsLinkIntoTheServersAdministration() {
        let server = URL(string: "https://mail.example.test")!
        // The web admin pages live at the top level (src/app/(admin)/*), not under /admin/.
        let expected: [WebOnlyAction: String] = [
            .providerCredentials: "https://mail.example.test/domains",
            .brandingEdit: "https://mail.example.test/branding",
            .backupRestore: "https://mail.example.test/backups",
            .backupDownload: "https://mail.example.test/backups",
            .primaryTransfer: "https://mail.example.test/accounts",
            .adminAPIKeys: "https://mail.example.test/api-keys",
            .administration: "https://mail.example.test/admin",
        ]
        for action in WebOnlyAction.allCases {
            #expect(action.url(server: server).absoluteString == expected[action])
        }
        #expect(WebOnlyAction.providerCredentials.url(server: server) != WebOnlyAction.brandingEdit.url(server: server))
        #expect(Set(WebOnlyAction.allCases.map(\.path)).count >= 5)
    }
}
