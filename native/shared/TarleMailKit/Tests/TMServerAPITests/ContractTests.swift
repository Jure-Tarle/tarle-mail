import Foundation
import TMModel
import TMNetworking
import TMServerAPI
import Testing

// Contract tests of the `/api/v1` route groups against the B11 fixtures of a local server (plans/03 S11). Every group has a
// success case, a 401 (unknown key), a 403 (key without the scope) and a validation error. Run them with
// `scripts/contract-server.sh start` and `TM_CONTRACT_ENV=$PWD/.contract.env swift test --filter Contract`; without the
// environment they are skipped. The suites change fixture data only in ways they undo or that a rerun does not notice.

// MARK: Me, admin session and devices

@Suite("Contract.me", .tags(.contract), .serialized, .enabled(if: ContractEnvironment.isConfigured, ContractEnvironment.skipMessage))
struct ContractMeTests {
    @Test func profileShowsTheFixtureAccount() async throws {
        let environment = try ContractEnvironment.required()
        let me = try await ContractSession.shared.client(.user).me.profile()
        #expect(me.email == (try environment.value("TM_USER_EMAIL")))
        #expect(me.id == (try environment.value("TM_USER_ID")))
        #expect(me.role == .user)
        #expect(me.keyKind == .device)
        #expect(me.scopes.contains("jmap") && ContractSession.appScopes.allSatisfy(me.scopes.contains))
        #expect(me.attachmentPolicy.maxMb > 0)
        #expect(me.mailboxes.filter { $0.type == .shared }.count == 4)
    }

    @Test func profileOfAnAccountWithoutDriveHasNoDriveScope() async throws {
        let me = try await ContractSession.shared.client(.noDrive).me.profile()
        #expect(me.driveEnabled == false)
        #expect(!me.scopes.contains("drive"))
        #expect(me.scopes.contains("settings"))
    }

    @Test func profileWithAnUnknownKeyIsUnauthorized() async throws {
        try await expectUnauthorized { try await $0.me.profile() }
    }

    @Test func aKeyWithoutRequestedScopesStillReachesMe() async throws {
        // The 403 of GET /api/v1/me needs a key without `jmap`, which a device login never issues.
        let me = try await ContractSession.shared.client(.user, scopes: []).me.profile()
        #expect(me.scopes == ["jmap"])
    }

    // MARK: Admin session

    @Test func adminSessionIssuesATokenWithTheRoleScopesAndEndsAgain() async throws {
        let environment = try ContractEnvironment.required()
        // A key of its own: a second sign-in on the shared admin key would revoke the token other suites use.
        let key = try await ContractSession.shared.key(.admin, scopes: ["settings"])
        let me = try ContractSession.client(key: key).me
        let session = try await me.startAdminSession(
            password: try environment.value("TM_ADMIN_PASSWORD"), code: try #require(TOTP.code(secret: try environment.value("TM_ADMIN_TOTP_SECRET"))))
        #expect(!session.token.isEmpty)
        #expect(Set(session.scopes) == ["admin:users", "admin:domains", "admin:system"])
        #expect(session.expiresAt > .now.addingTimeInterval(11 * 3600))
        try await me.endAdminSession(token: session.token)
        let ended = try ContractSession.client(key: key, adminToken: session.token)
        await #expect(throws: AdminAccessError.tokenExpiredOrMissing) { _ = try await ended.adminSystem.general() }
    }

    @Test func delegatedAdminTokenCarriesOnlyTheUsersScope() async throws {
        let environment = try ContractEnvironment.required()
        let key = try await ContractSession.shared.key(.delegatedAdmin, scopes: ["settings"])
        let session = try await ContractSession.client(key: key).me.startAdminSession(
            password: try environment.value("TM_DELEGATED_ADMIN_PASSWORD"),
            code: try #require(TOTP.code(secret: try environment.value("TM_ADMIN_TOTP_SECRET"))))
        #expect(session.scopes == ["admin:users"])
    }

    @Test func adminSessionRefusesAWrongCodeAndAWrongPassword() async throws {
        let environment = try ContractEnvironment.required()
        let me = try await ContractSession.shared.client(.admin, scopes: []).me
        let valid = try #require(TOTP.code(secret: try environment.value("TM_ADMIN_TOTP_SECRET")))
        let wrong = valid == "000000" ? "000001" : "000000"
        await #expect(throws: AdminSessionError.codeMismatch) {
            _ = try await me.startAdminSession(password: try environment.value("TM_ADMIN_PASSWORD"), code: wrong)
        }
        await #expect(throws: AdminSessionError.passwordIncorrect) {
            _ = try await me.startAdminSession(password: "not-the-password", code: valid)
        }
    }

    @Test func adminSessionIsForAdminsOnly() async throws {
        let me = try await ContractSession.shared.client(.user, scopes: []).me
        await #expect(throws: AdminSessionError.adminRequired) {
            _ = try await me.startAdminSession(password: try ContractEnvironment.required().value("TM_USER_PASSWORD"), code: "123456")
        }
    }

    @Test func adminSessionWithAnUnknownKeyIsUnauthorized() async throws {
        let me = try ContractSession.client(key: unknownKey).me
        await #expect(throws: AdminSessionError.api(.unauthorized(message: "Unauthorized"))) {
            _ = try await me.startAdminSession(password: "x", code: "123456")
        }
    }

    @Test func adminSessionWithAMalformedBodyIsInvalidRequest() async throws {
        let key = try await ContractSession.shared.key(.admin, scopes: [])
        let answer = try await raw("POST", "api/v1/me/admin-session", key: key, body: "{")
        #expect(answer.status == 400)
        #expect(answer.error == "invalid_request")
    }

    // MARK: Devices

    @Test func devicesListTheOwnKeysAndRevokeOne() async throws {
        let api = try await ContractSession.shared.client(.user).settings
        let before = try await api.devices()
        #expect(!before.isEmpty)
        let target = try #require(before.first { $0.name == "Contract test" })
        #expect(target.scopes.contains("jmap"))
        // A key of its own, so no suite loses the key it holds.
        let disposable = try await ContractSession.shared.key(.user, scopes: ["settings", "contacts"])
        let own = try ContractSession.client(key: disposable).settings
        let devices = try await own.devices()
        #expect(devices.contains { $0.scopes == ["jmap", "settings", "contacts"] })
        let mine = try #require(devices.first { $0.scopes == ["jmap", "settings", "contacts"] })
        try await own.revokeDevice(id: mine.id)
        await #expect(throws: APIError.unauthorized(message: "Unauthorized")) { _ = try await own.devices() }
    }

    @Test func revokingAnUnknownDeviceIsNotFound() async throws {
        let api = try await ContractSession.shared.client(.user).settings
        await #expect(throws: APIError.notFound(message: "Device not found")) { try await api.revokeDevice(id: "key_does_not_exist") }
    }

    @Test func devicesWithAnUnknownKeyAreUnauthorized() async throws {
        try await expectUnauthorized { try await $0.settings.devices() }
    }

    @Test func devicesWithoutTheSettingsScopeAreForbidden() async throws {
        try await expectForbidden { try await $0.settings.devices() }
    }
}

// MARK: Settings

@Suite("Contract.settings", .tags(.contract), .serialized, .enabled(if: ContractEnvironment.isConfigured, ContractEnvironment.skipMessage))
struct ContractSettingsTests {
    private let environment: ContractEnvironment
    private let api: SettingsAPI

    init() async throws {
        environment = try ContractEnvironment.required()
        api = try await ContractSession.shared.client(.user).settings
    }

    @Test func profileCanBeReadAndRenamed() async throws {
        let profile = try await api.profile()
        #expect(profile.email == (try environment.value("TM_USER_EMAIL")))
        let renamed = try await api.updateProfile(ProfileUpdate(name: "Contract Renamed", resetEmail: profile.resetEmail ?? ""))
        #expect(renamed.name == "Contract Renamed")
        let restored = try await api.updateProfile(ProfileUpdate(name: profile.name, resetEmail: profile.resetEmail ?? ""))
        #expect(restored.name == profile.name)
    }

    @Test func timeZoneIsSetAndCleared() async throws {
        let before = try await api.profile()
        #expect(try await api.setTimeZone("Europe/Berlin") == "Europe/Berlin")
        #expect(try await api.setTimeZone(nil) == nil)
        _ = before
    }

    @Test func composeSettingsRoundTrip() async throws {
        let before = try await api.compose()
        let updated = try await api.updateCompose(ComposeSettingsUpdate(trackOpensDefault: !before.trackOpensDefault, undoSendSeconds: 15))
        #expect(updated.trackOpensDefault == !before.trackOpensDefault && updated.undoSendSeconds == 15)
        #expect(try await api.compose() == updated)
        _ = try await api.updateCompose(ComposeSettingsUpdate(trackOpensDefault: before.trackOpensDefault, undoSendSeconds: before.undoSendSeconds))
        #expect(try await api.compose() == before)
    }

    @Test func switchesRoundTrip() async throws {
        let spam = try await api.spamProtection()
        #expect(try await api.setSpamProtection(!spam) == !spam)
        #expect(try await api.setSpamProtection(spam) == spam)
        let addresses = try await api.recipientAddresses()
        #expect(try await api.setRecipientAddresses(!addresses) == !addresses)
        #expect(try await api.setRecipientAddresses(addresses) == addresses)
        let shortcuts = try await api.shortcuts()
        #expect(try await api.setShortcuts(!shortcuts) == !shortcuts)
        #expect(try await api.setShortcuts(shortcuts) == shortcuts)
    }

    @Test func trashRetentionRoundTrip() async throws {
        let before = try await api.trashRetentionDays()
        #expect(try await api.setTrashRetentionDays(30) == 30)
        #expect(try await api.trashRetentionDays() == 30)
        #expect(try await api.setTrashRetentionDays(before) == before)
    }

    @Test func remoteContentModeAndSenders() async throws {
        let before = try await api.remoteContent()
        #expect(before.mode == .ask)  // the fixture's mode
        #expect(try await api.setRemoteContentMode(.newSender) == .newSender)
        let sender = "\(uniqueName("sender"))@images.native.test"
        try await api.allowRemoteContent(from: sender)
        #expect(try await api.remoteContent(sender: sender).senderAllowed == true)
        #expect(try await api.remoteContentSenders().senders?.contains(sender) == true)
        try await api.forgetRemoteContent(from: sender)
        #expect(try await api.remoteContent(sender: sender).senderAllowed == false)
        #expect(try await api.setRemoteContentMode(before.mode) == before.mode)
    }

    @Test func attachmentPolicyMatchesMe() async throws {
        let me = try await ContractSession.shared.client(.user).me.profile()
        #expect(try await api.attachmentPolicy() == me.attachmentPolicy)
    }

    @Test func mailboxSettingsCanBeReadAndChanged() async throws {
        let id = try environment.value("TM_USER_MAILBOX_ID")
        let before = try await api.mailbox(id: id)
        #expect(before.id == id && before.isPrimary && before.hostname == "native.test")
        let signature = "Contract signature \(uniqueName("sig"))"
        let changed = try await api.updateMailbox(id: id, MailboxSettingsUpdate(signature: .set(signature), autoReplyEnabled: false))
        #expect(changed.signature == signature)
        let restored = try await api.updateMailbox(
            id: id, MailboxSettingsUpdate(signature: before.signature.map { .set($0) } ?? .clear))
        #expect(restored.signature == before.signature)
    }

    @Test func mailboxPreferencesOrderAndColor() async throws {
        let preferences = try await api.mailboxPreferences()
        let id = try environment.value("TM_USER_MAILBOX_ID")
        let order = try await api.setMailboxOrder(preferences.mailboxIds.isEmpty ? [id] : preferences.mailboxIds)
        #expect(!order.isEmpty)
        let colors = try await api.setMailboxColor(mailboxID: id, color: "#0b57d0")
        #expect(colors[id] == "#0b57d0")
        let cleared = try await api.setMailboxColor(mailboxID: id, color: nil)
        #expect(cleared[id] == nil)
    }

    @Test func routingRulesAreCreatedChangedAndDeleted() async throws {
        let id = try environment.value("TM_USER_MAILBOX_ID")
        let value = uniqueName("rule")
        let ruleID = try await api.createRoutingRule(RoutingRuleInput(mailboxID: id, matchValue: value, destination: .trash, priority: 5))
        var rules = try await api.routingRules(mailboxID: id)
        let created = try #require(rules.first { $0.id == ruleID })
        #expect(created.matchValue == value && created.priority == 5 && created.action == "trash")
        try await api.updateRoutingRule(id: ruleID, RoutingRuleInput(mailboxID: id, matchValue: value, destination: .spam, priority: 6))
        rules = try await api.routingRules(mailboxID: id)
        #expect(rules.first { $0.id == ruleID }?.action == "spam")
        try await api.deleteRoutingRule(id: ruleID)
        #expect(try await api.routingRules(mailboxID: id).contains { $0.id == ruleID } == false)
    }

    @Test func sharedMailboxWithReadOnlyAccessCannotBeChanged() async throws {
        let id = try environment.value("TM_SHARED_READ_ONLY_ID")
        #expect(try await api.mailbox(id: id).permission == "read_only")
        await #expect(throws: APIError.notFound(message: "Mailbox not found")) {
            _ = try await api.updateMailbox(id: id, MailboxSettingsUpdate(signature: .set("nope")))
        }
    }

    // MARK: Errors

    @Test func invalidValuesAreBadRequests() async throws {
        let compose = await #expect(throws: APIError.self) { _ = try await api.updateCompose(ComposeSettingsUpdate(undoSendSeconds: 7)) }
        #expect(compose.isBadRequest, "undoSendSeconds 7: \(String(describing: compose))")
        let retention = await #expect(throws: APIError.self) { _ = try await api.setTrashRetentionDays(1_000) }
        #expect(retention.isBadRequest, "1000 days: \(String(describing: retention))")
        let zone = await #expect(throws: APIError.self) { _ = try await api.setTimeZone("Mars/Olympus") }
        #expect(zone.isBadRequest, "time zone: \(String(describing: zone))")
    }

    @Test func aMailboxPatchWithAnotherFieldIsABadRequest() async throws {
        let key = try await ContractSession.shared.key(.user)
        let id = try environment.value("TM_USER_MAILBOX_ID")
        let answer = try await raw("PATCH", "api/v1/settings/mailboxes/\(id)", key: key, body: #"{"storageLimitGb":5}"#)
        #expect(answer.status == 400)
        let malformed = try await raw("PATCH", "api/v1/settings/mailboxes/\(id)", key: key, body: "{")
        #expect(malformed.status == 400)
    }

    @Test func aRoutingRuleWithoutAValueIsABadRequest() async throws {
        let id = try environment.value("TM_USER_MAILBOX_ID")
        await #expect {
            _ = try await api.createRoutingRule(RoutingRuleInput(mailboxID: id, matchValue: "", destination: .trash))
        } throws: { error in
            if case APIError.badRequest = error { return true }
            return false
        }
    }

    @Test func unknownMailboxAndRuleAreNotFound() async throws {
        await #expect(throws: APIError.notFound(message: "Mailbox not found")) { _ = try await api.mailbox(id: "nfx-mbx-does-not-exist") }
        await #expect { try await api.deleteRoutingRule(id: "rule_does_not_exist") } throws: { error in
            if case APIError.notFound = error { return true }
            return false
        }
    }

    @Test func remoteImageProxyRefusesWhatItMayNotFetch() async throws {
        let key = try await ContractSession.shared.key(.user, scopes: [])
        let refused = try await raw("GET", "api/v1/remote-images?url=http%3A%2F%2Flocalhost%2Fa.png", key: key)
        #expect(refused.status == 400)
        let missing = try await raw("GET", "api/v1/remote-images", key: key)
        #expect(missing.status == 400)
        let unauthorized = try await raw("GET", "api/v1/remote-images?url=https%3A%2F%2Fexample.com%2Fa.png", key: unknownKey)
        #expect(unauthorized.status == 401)
    }

    @Test func settingsWithAnUnknownKeyAreUnauthorized() async throws {
        try await expectUnauthorized { try await $0.settings.profile() }
        try await expectUnauthorized { try await $0.settings.updateCompose(ComposeSettingsUpdate(undoSendSeconds: 5)) }
        try await expectUnauthorized { try await $0.settings.routingRules(mailboxID: "x") }
    }

    @Test func settingsWithoutTheScopeAreForbidden() async throws {
        try await expectForbidden { try await $0.settings.profile() }
        try await expectForbidden { try await $0.settings.compose() }
        try await expectForbidden { try await $0.settings.mailbox(id: "nfx-mbx-user") }
        try await expectForbidden { try await $0.settings.setSpamProtection(true) }
    }
}

// MARK: Contacts

@Suite("Contract.contacts", .tags(.contract), .serialized, .enabled(if: ContractEnvironment.isConfigured, ContractEnvironment.skipMessage))
struct ContractContactsTests {
    private let environment: ContractEnvironment
    private let api: ContactsAPI
    private let mailbox: String

    init() async throws {
        environment = try ContractEnvironment.required()
        api = try await ContractSession.shared.client(.user).contacts
        mailbox = try environment.value("TM_USER_MAILBOX_ID")
    }

    @Test func aContactIsCreatedRenamedFoundAndDeleted() async throws {
        let address = "\(uniqueName("contact"))@contacts.native.test"
        let created = try await api.create(mailboxID: mailbox, address: address, displayName: "Casey Contract")
        #expect(created.email == address && created.displayName == "Casey Contract" && created.source == .manual)
        #expect(try await api.contact(mailboxID: mailbox, address: address).displayName == "Casey Contract")
        #expect(try await api.list(mailboxID: mailbox, query: address).map(\.email) == [address])
        #expect(try await api.search(query: "Casey", mailboxID: mailbox).contains { $0.email == address })
        let renamed = try await api.update(mailboxID: mailbox, address: address, displayName: "Casey Renamed")
        #expect(renamed.displayName == "Casey Renamed")
        try await api.delete(mailboxID: mailbox, address: address)
        #expect(try await api.contact(mailboxID: mailbox, address: address).source == nil)
    }

    @Test func listingIsAlphabeticalAndCapped() async throws {
        let page = try await api.list(mailboxID: mailbox, limit: 5)
        #expect(page.count <= 5)
        let names = page.map { ($0.displayName ?? $0.email).lowercased() }
        #expect(names == names.sorted())
    }

    @Test func blockingAddsAndUnblockingClearsTheFlag() async throws {
        let address = "\(uniqueName("blocked"))@contacts.native.test"
        let blocked = try await api.block(mailboxID: mailbox, address: address)
        #expect(blocked.blocked)
        #expect(try await api.contact(mailboxID: mailbox, address: address).blocked)
        let unblocked = try await api.unblock(mailboxID: mailbox, address: address)
        #expect(!unblocked.blocked)
        try await api.delete(mailboxID: mailbox, address: address)
    }

    @Test func contactWithoutAnAvatarAnswersNil() async throws {
        #expect(try await api.avatar(mailboxID: mailbox, address: "nobody@contacts.native.test") == nil)
    }

    @Test func someoneElsesMailboxIsNotFound() async throws {
        let other = try environment.value("TM_DRIVE_MAILBOX_ID")
        await #expect(throws: APIError.notFound(message: "Mailbox not found")) { _ = try await api.list(mailboxID: other) }
        await #expect(throws: APIError.notFound(message: "Mailbox not found")) {
            _ = try await api.create(mailboxID: other, address: "x@contacts.native.test")
        }
    }

    @Test func readOnlySharedMailboxAllowsNoChange() async throws {
        let shared = try environment.value("TM_SHARED_READ_ONLY_ID")
        _ = try await api.list(mailboxID: shared)
        await #expect(throws: APIError.notFound(message: "Mailbox not found")) {
            _ = try await api.create(mailboxID: shared, address: "x@contacts.native.test")
        }
    }

    @Test func invalidInputIsABadRequest() async throws {
        let key = try await ContractSession.shared.key(.user)
        let notAnAddress = await #expect(throws: APIError.self) { _ = try await api.create(mailboxID: mailbox, address: "not-an-address") }
        #expect(notAnAddress.isBadRequest, "not an address: \(String(describing: notAnAddress))")
        let longName = String(repeating: "x", count: 101)
        let tooLong = await #expect(throws: APIError.self) {
            _ = try await api.create(mailboxID: mailbox, address: "long@contacts.native.test", displayName: longName)
        }
        #expect(tooLong.isBadRequest, "101 characters: \(String(describing: tooLong))")
        let noMailbox = try await raw("GET", "api/v1/contacts/search?q=a", key: key)
        #expect(noMailbox.status == 400)
        let malformed = try await raw("POST", "api/v1/contacts", key: key, body: "{")
        #expect(malformed.status == 400)
    }

    @Test func contactsWithAnUnknownKeyAreUnauthorized() async throws {
        try await expectUnauthorized { [mailbox] in try await $0.contacts.list(mailboxID: mailbox) }
        try await expectUnauthorized { [mailbox] in try await $0.contacts.search(query: "a", mailboxID: mailbox) }
    }

    @Test func contactsWithoutTheScopeAreForbidden() async throws {
        try await expectForbidden { [mailbox] in try await $0.contacts.list(mailboxID: mailbox) }
        try await expectForbidden { [mailbox] in try await $0.contacts.create(mailboxID: mailbox, address: "x@contacts.native.test") }
        try await expectForbidden { [mailbox] in try await $0.contacts.block(mailboxID: mailbox, address: "x@contacts.native.test") }
    }
}
