import Foundation
import Testing
import TMModel
import TMNetworking
import TMServerAPI
@testable import TMFeatures

@MainActor
struct UsersAdminModelTests {
    private let accounts = "\(adminBase)/accounts"

    private func list() -> String {
        accountListJSON([
            accountJSON("u1", name: "Jure", role: "admin", primary: true),
            accountJSON("u2", name: "Bob"),
            accountJSON("u3", name: "Carla", disabled: true),
            accountJSON("u4", name: "Dora", deleted: true),
            accountJSON("u5", name: "Eva", role: "admin"),
        ])
    }

    private func make(
        profile: String = adminProfileJSON(), scopes: [String] = ["admin:users", "admin:domains", "admin:system"]
    ) async throws -> (model: UsersAdminModel, f: AdminFixture) {
        let f = try await AdminFixture.unlocked(profile: profile, scopes: scopes)
        f.http.json("GET", accounts, list())
        return (UsersAdminModel(context: f.context), f)
    }

    // MARK: List

    @Test func loadsTheAccountsAndSeats() async throws {
        let (model, _) = try await make()
        #expect(model.state == .idle)
        await model.load()
        #expect(model.state == .loaded && model.accounts.count == 5)
        #expect(model.seats?.limit == 10 && model.seats?.used == 5)
    }

    @Test func accountsCarryTheStorageTheServerReports() async throws {
        let f = try await AdminFixture.unlocked()
        f.http.json(
            "GET", accounts,
            accountListJSON([accountJSON("u2", name: "Bob", storageUsedBytes: 2048), accountJSON("u3", name: "Carla")]))
        let model = UsersAdminModel(context: f.context)
        await model.load()
        #expect(model.accounts.first { $0.id == "u2" }?.storageUsedBytes == 2048)
        // An older server does not report it.
        #expect(model.accounts.first { $0.id == "u3" }?.storageUsedBytes == nil)
    }

    @Test func searchAndFilterNarrowTheList() async throws {
        let (model, _) = try await make()
        await model.load()
        model.filter = .active
        #expect(model.filteredAccounts.map(\.name) == ["Jure", "Bob", "Eva"])
        model.filter = .disabled
        #expect(model.filteredAccounts.map(\.name) == ["Carla"])
        model.filter = .deleted
        #expect(model.filteredAccounts.map(\.name) == ["Dora"])
        model.filter = .all
        model.query = " bob@EXAMPLE "
        #expect(model.filteredAccounts.map(\.name) == ["Bob"])
        model.query = "zzz"
        #expect(model.filteredAccounts.isEmpty)
    }

    @Test func failuresAreNamed() async throws {
        let (model, f) = try await make()
        f.http.fail("GET", accounts, .transport(.notConnectedToInternet))
        await model.load()
        #expect(model.state == .failed(.offline))
        f.http.fail("GET", accounts, .forbidden(body: Data(#"{"error":"Forbidden"}"#.utf8)))
        await model.load()
        #expect(model.state == .failed(.forbidden))
    }

    // MARK: Delegated admin

    @Test func aDelegatedAdminCannotTouchAdminsOrRoles() async throws {
        let (model, f) = try await make(profile: adminProfileJSON(primary: false, canManageUsers: true))
        await model.load()
        let admin = try #require(model.accounts.first { $0.id == "u5" })
        let user = try #require(model.accounts.first { $0.id == "u2" })
        for action in [UsersAdminModel.Action.edit, .resetPassword, .recoveryLink, .delete] {
            #expect(model.availability(of: action, for: admin) == .disabled(.adminAccount))
            #expect(model.availability(of: action, for: user).isAvailable)
        }
        #expect(model.availability(of: .changeRole, for: user) == .disabled(.needsPrimaryAdmin))
        #expect(model.availability(of: .changeAdminRights, for: user) == .disabled(.needsPrimaryAdmin))
        #expect(model.availability(of: .createAdmin, for: user) == .disabled(.needsPrimaryAdmin))

        // Creating an admin is refused before a request.
        #expect(await model.create(username: "new", domainID: "dom_1", password: "longenough1", role: .admin) == nil)
        #expect(model.problem == .forbidden)
        #expect(f.http.requests("POST", accounts).isEmpty)
    }

    @Test func aDelegatedAdminCannotSaveARoleOrRightsChange() async throws {
        let (model, f) = try await make(profile: adminProfileJSON(primary: false, canManageUsers: true))
        f.http.json("GET", "\(accounts)/u2", accountDetailJSON("u2", name: "Bob"))
        f.http.json("GET", "\(accounts)/u2/mailboxes", #"{"mailboxes":[]}"#)
        await model.loadDetail(id: "u2")
        var edit = try UsersAdminModel.Edit(#require(model.detail))
        edit.role = .admin
        #expect(await model.save(edit) == false && model.problem == .forbidden)
        edit.role = .user
        edit.canManageDomains = true
        #expect(await model.save(edit) == false && model.problem == .forbidden)
        #expect(f.http.requests("PATCH", "\(accounts)/u2").isEmpty)
    }

    @Test func thePrimaryAdminMayDoEverythingExceptHarmingItself() async throws {
        let (model, _) = try await make()
        await model.load()
        let me = try #require(model.accounts.first { $0.id == "u1" })
        let other = try #require(model.accounts.first { $0.id == "u5" })
        let deleted = try #require(model.accounts.first { $0.id == "u4" })
        #expect(model.availability(of: .changeRole, for: other).isAvailable)
        #expect(model.availability(of: .createAdmin, for: other).isAvailable)
        #expect(model.availability(of: .delete, for: me) == .disabled(.ownAccount))
        #expect(model.availability(of: .delete, for: other).isAvailable)
        #expect(model.availability(of: .edit, for: deleted) == .disabled(.deletedAccount))
        #expect(model.availability(of: .restore, for: deleted).isAvailable)
        #expect(model.availability(of: .restore, for: other) == .disabled(.notEditable))
    }

    @Test func thePrimaryAdminAccountCannotBeDeletedByAnotherAdmin() async throws {
        let (model, f) = try await make(profile: adminProfileJSON(primary: false, canManageUsers: true))
        f.http.json(
            "GET", accounts, accountListJSON([accountJSON("u7", name: "Boss", role: "user", primary: true)]))
        await model.load()
        let boss = try #require(model.accounts.first)
        #expect(model.availability(of: .delete, for: boss) == .disabled(.primaryAdminAccount))
    }

    // MARK: Create

    @Test func createsAnAccountAfterChecks() async throws {
        let (model, f) = try await make()
        f.http.json("POST", accounts, #"{"account":\#(accountJSON("u9", name: "Neu"))}"#, status: 201)
        await model.load()
        #expect(await model.create(username: "a@b", domainID: "dom_1", password: "longenough1") == nil)
        #expect(model.problem == .invalid("Enter a user name without @ or spaces."))
        #expect(await model.create(username: "neu", domainID: "dom_1", password: "short") == nil)
        #expect(model.problem == .invalid("The password needs 8 to 128 characters."))
        #expect(f.http.requests("POST", accounts).isEmpty)

        let created = await model.create(
            username: " neu ", domainID: "dom_1", password: "longenough1", role: .admin,
            aliases: [.init(domainID: "dom_2", localPart: "n")])
        #expect(created?.id == "u9" && model.accounts.last?.id == "u9" && model.problem == nil)
        let sent = try jsonBody(try #require(f.http.requests("POST", accounts).last))
        #expect(sent["username"] as? String == "neu" && sent["role"] as? String == "admin")
        #expect((sent["aliases"] as? [[String: Any]])?.first?["localPart"] as? String == "n")
        #expect(f.tokenOf(try #require(f.http.requests("POST", accounts).last)) == adminToken)
    }

    @Test func aTakenAddressIsAConflict() async throws {
        let (model, f) = try await make()
        f.http.fail("POST", accounts, .client(status: 409, body: Data(#"{"error":"Address taken"}"#.utf8)))
        #expect(await model.create(username: "bob", domainID: "dom_1", password: "longenough1") == nil)
        #expect(model.problem == .conflict("Address taken"))
    }

    @Test func generatedPasswordsAreStrongAndVary() {
        let passwords = (0..<20).map { _ in UsersAdminModel.generatePassword() }
        #expect(Set(passwords).count == 20)
        for password in passwords {
            #expect(password.count == 20 && UsersAdminModel.passwordLengths.contains(password.count))
            #expect(password.contains { $0.isLowercase } && password.contains { $0.isUppercase })
            #expect(password.contains { $0.isNumber } && password.contains { !$0.isLetter && !$0.isNumber })
        }
        #expect(UsersAdminModel.generatePassword(length: 4).count == 4)
    }

    // MARK: Detail and save

    @Test func savesOnlyWhatChanged() async throws {
        let (model, f) = try await make()
        f.http.json("GET", "\(accounts)/u2", accountDetailJSON("u2", name: "Bob"))
        f.http.json("GET", "\(accounts)/u2/mailboxes", #"{"mailboxes":[{"id":"mb_1","localPart":"bob","displayName":null,"domainId":"d","hostname":"example.com"}]}"#)
        f.http.json("PATCH", "\(accounts)/u2", #"{"ok":true}"#)
        await model.loadDetail(id: "u2")
        #expect(model.detailState == .loaded && model.detailMailboxes.map(\.address) == ["bob@example.com"])
        var edit = try UsersAdminModel.Edit(#require(model.detail))
        edit.name = " Robert "
        edit.driveEnabled = true
        edit.forwardingEmail = "bob@elsewhere.test"
        #expect(await model.save(edit))
        let sent = try jsonBody(try #require(f.http.requests("PATCH", "\(accounts)/u2").last))
        #expect(sent["name"] as? String == "Robert" && sent["role"] as? String == "user")
        #expect(sent["disabled"] as? Bool == false && sent["canManageMailboxes"] as? Bool == true)
        #expect(sent["driveEnabled"] as? Bool == true && sent["forwardingEmail"] as? String == "bob@elsewhere.test")
        #expect(sent["canManageDomains"] == nil && sent["canManageUsers"] == nil && sent["password"] == nil)
    }

    @Test func primaryAdminChangesRoleAndRights() async throws {
        let (model, f) = try await make()
        f.http.json("GET", "\(accounts)/u2", accountDetailJSON("u2", name: "Bob"))
        f.http.json("GET", "\(accounts)/u2/mailboxes", #"{"mailboxes":[]}"#)
        f.http.json("PATCH", "\(accounts)/u2", #"{"ok":true}"#)
        await model.loadDetail(id: "u2")
        var edit = try UsersAdminModel.Edit(#require(model.detail))
        edit.role = .admin
        edit.canManageDomains = true
        #expect(await model.save(edit))
        let sent = try jsonBody(try #require(f.http.requests("PATCH", "\(accounts)/u2").last))
        #expect(sent["role"] as? String == "admin" && sent["canManageDomains"] as? Bool == true)
        #expect(sent["canManageUsers"] as? Bool == false)
    }

    @Test func anEmptyNameIsRefused() async throws {
        let (model, f) = try await make()
        f.http.json("GET", "\(accounts)/u2", accountDetailJSON("u2", name: "Bob"))
        f.http.json("GET", "\(accounts)/u2/mailboxes", #"{"mailboxes":[]}"#)
        await model.loadDetail(id: "u2")
        var edit = try UsersAdminModel.Edit(#require(model.detail))
        edit.name = "  "
        #expect(await model.save(edit) == false)
        #expect(f.http.requests("PATCH", "\(accounts)/u2").isEmpty)
    }

    // MARK: Password reset and recovery link

    @Test func passwordResetGoesThroughStepUpThenTheChange() async throws {
        let (model, f) = try await make()
        f.http.json("GET", "\(accounts)/u2", accountDetailJSON("u2", name: "Bob"))
        f.http.json("GET", "\(accounts)/u2/mailboxes", #"{"mailboxes":[]}"#)
        f.http.json("POST", stepUpPath, #"{"stepUpToken":"su_1","expiresInSeconds":600}"#)
        f.http.json("PATCH", "\(accounts)/u2", #"{"ok":true}"#)
        await model.loadDetail(id: "u2")
        #expect(await model.resetPassword(newPassword: "brand-new-pass", adminPassword: "admin-pw", code: " 654321 "))

        let step = try jsonBody(try #require(f.http.requests("POST", stepUpPath).last))
        #expect(step["password"] as? String == "admin-pw" && step["code"] as? String == "654321")
        #expect(step["action"] as? String == "admin.password_reset" && step["targetUserId"] as? String == "u2")
        let patch = try jsonBody(try #require(f.http.requests("PATCH", "\(accounts)/u2").last))
        #expect(patch["password"] as? String == "brand-new-pass" && patch["stepUpToken"] as? String == "su_1")
        #expect(patch["name"] as? String == "Bob" && patch["role"] as? String == "user")
        // Step-up first, then the change, each with the admin token.
        #expect(f.tokenOf(try #require(f.http.requests("POST", stepUpPath).last)) == adminToken)
        #expect(f.tokenOf(try #require(f.http.requests("PATCH", "\(accounts)/u2").last)) == adminToken)
    }

    @Test func aRefusedStepUpChangesNothing() async throws {
        let (model, f) = try await make()
        f.http.json("GET", "\(accounts)/u2", accountDetailJSON("u2", name: "Bob"))
        f.http.json("GET", "\(accounts)/u2/mailboxes", #"{"mailboxes":[]}"#)
        f.http.fail("POST", stepUpPath, .unauthorized(body: Data(#"{"error":"code_mismatch"}"#.utf8)))
        f.http.json("PATCH", "\(accounts)/u2", #"{"ok":true}"#)
        await model.loadDetail(id: "u2")
        #expect(await model.resetPassword(newPassword: "brand-new-pass", adminPassword: "admin-pw", code: "000000") == false)
        #expect(model.problem == .session(.codeMismatch))
        #expect(f.http.requests("PATCH", "\(accounts)/u2").isEmpty)
    }

    @Test func aTooShortNewPasswordNeverReachesTheServer() async throws {
        let (model, f) = try await make()
        f.http.json("GET", "\(accounts)/u2", accountDetailJSON("u2", name: "Bob"))
        f.http.json("GET", "\(accounts)/u2/mailboxes", #"{"mailboxes":[]}"#)
        await model.loadDetail(id: "u2")
        #expect(await model.resetPassword(newPassword: "short", adminPassword: "pw", code: "123456") == false)
        #expect(model.problem == .invalid("The password needs 8 to 128 characters."))
        #expect(f.http.requests("POST", stepUpPath).isEmpty)
    }

    @Test func aPasskeyOnlyAccountGetsARecoveryLinkInsteadOfAPassword() async throws {
        let (model, f) = try await make()
        f.http.json("GET", "\(accounts)/u2", accountDetailJSON("u2", name: "Bob", passwordSet: false))
        f.http.json("GET", "\(accounts)/u2/mailboxes", #"{"mailboxes":[]}"#)
        f.http.json("POST", stepUpPath, #"{"stepUpToken":"su_2"}"#)
        f.http.json("POST", "\(accounts)/u2/recovery", #"{"link":"https://mail.example.test/recover/abc","expiresInMinutes":30}"#)
        await model.loadDetail(id: "u2")
        #expect(model.availability(of: .resetPassword) == .disabled(.passkeyOnly))
        #expect(await model.resetPassword(newPassword: "brand-new-pass", adminPassword: "pw", code: "1") == false)
        #expect(f.http.requests("POST", stepUpPath).isEmpty)

        #expect(await model.createRecoveryLink(adminPassword: "pw", code: "123456"))
        #expect(model.recoveryLink?.expiresInMinutes == 30 && model.recoveryLink?.link.lastPathComponent == "abc")
        let step = try jsonBody(try #require(f.http.requests("POST", stepUpPath).last))
        #expect(step["action"] as? String == "admin.recovery_link")
        let sent = try jsonBody(try #require(f.http.requests("POST", "\(accounts)/u2/recovery").last))
        #expect(sent["stepUpToken"] as? String == "su_2")
        model.dismissRecoveryLink()
        #expect(model.recoveryLink == nil)
    }

    @Test func stepUpWithoutALiveTokenRelocks() async throws {
        let (model, f) = try await make()
        f.http.json("GET", "\(accounts)/u2", accountDetailJSON("u2", name: "Bob"))
        f.http.json("GET", "\(accounts)/u2/mailboxes", #"{"mailboxes":[]}"#)
        await model.loadDetail(id: "u2")
        f.clock.advance(by: 13 * 3600)
        #expect(await model.resetPassword(newPassword: "brand-new-pass", adminPassword: "pw", code: "123456") == false)
        #expect(model.problem == .relocked)
        #expect(f.http.requests("POST", stepUpPath).isEmpty && !f.context.isUnlocked)
    }

    // MARK: Delete and restore

    @Test func deleteNeedsTheTypedName() async throws {
        let (model, f) = try await make()
        f.http.json("DELETE", accounts, #"{"deleted":1}"#)
        await model.load()
        let bob = try #require(model.accounts.first { $0.id == "u2" })
        let carla = try #require(model.accounts.first { $0.id == "u3" })
        #expect(model.confirmationName(for: bob) == "Bob")
        #expect(await model.delete(bob, confirmation: "bob") == false)
        #expect(model.problem == .confirmationMismatch)
        #expect(f.http.requests("DELETE", accounts).isEmpty)

        #expect(await model.delete(bob, transferTo: carla, confirmation: " Bob "))
        let sent = try jsonBody(try #require(f.http.requests("DELETE", accounts).last))
        #expect(sent["ids"] as? [String] == ["u2"] && sent["transferToId"] as? String == "u3")
    }

    @Test func deleteWithoutTransferTargetAndWithBadTargets() async throws {
        let (model, f) = try await make()
        f.http.json("DELETE", accounts, #"{"deleted":1}"#)
        await model.load()
        let bob = try #require(model.accounts.first { $0.id == "u2" })
        let gone = try #require(model.accounts.first { $0.id == "u4" })
        #expect(await model.delete(bob, transferTo: bob, confirmation: "Bob") == false)
        #expect(await model.delete(bob, transferTo: gone, confirmation: "Bob") == false)
        #expect(f.http.requests("DELETE", accounts).isEmpty)
        #expect(await model.delete(bob, confirmation: "Bob"))
        #expect(try jsonBody(try #require(f.http.requests("DELETE", accounts).last))["transferToId"] == nil)
    }

    @Test func ownAccountCannotBeDeleted() async throws {
        let (model, f) = try await make()
        await model.load()
        let me = try #require(model.accounts.first { $0.id == "u1" })
        #expect(await model.delete(me, confirmation: "Jure") == false)
        #expect(model.problem == .forbidden && f.http.requests("DELETE", accounts).isEmpty)
    }

    @Test func restoresADeletedAccount() async throws {
        let (model, f) = try await make()
        f.http.json("POST", "\(accounts)/u4/restore", #"{"ok":true}"#)
        await model.load()
        let dora = try #require(model.accounts.first { $0.id == "u4" })
        let bob = try #require(model.accounts.first { $0.id == "u2" })
        #expect(await model.restore(bob) == false)
        #expect(await model.restore(dora))
        #expect(f.http.requests("POST", "\(accounts)/u4/restore").count == 1)
    }
}
