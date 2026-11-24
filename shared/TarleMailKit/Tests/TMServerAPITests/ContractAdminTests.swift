import Foundation
import TMModel
import TMNetworking
import TMServerAPI
import Testing

// Administration (`admin:users`, `admin:domains`, `admin:system`): device key plus admin token, as the apps use it. The fixtures
// give no admin a second factor, so `scripts/contract-server.sh` sets the documented fixture secret on the primary admin and the
// delegated admin in the disposable database (the admin session needs a TOTP code). The primary admin holds all three scopes,
// the delegated admin only `admin:users`.

/// 403 for an admin route: a token that does not carry the route's scope, or no admin rights at all.
private func isTokenRefusal(_ error: (any Error)?) -> Bool {
    if let error = error as? AdminAccessError, error == .tokenExpiredOrMissing { return true }
    if case APIError.forbidden? = error as? APIError { return true }
    return false
}

// MARK: Accounts and mailboxes

@Suite("Contract.adminUsers", .tags(.contract), .serialized, .enabled(if: ContractEnvironment.isConfigured, ContractEnvironment.skipMessage))
struct ContractAdminUsersTests {
    private let environment: ContractEnvironment
    private let api: AdminUsersAPI

    init() async throws {
        environment = try ContractEnvironment.required()
        api = try await ContractSession.shared.adminClient().adminUsers
    }

    @Test func accountListShowsTheFixtureAccountsAndSeats() async throws {
        let list = try await api.accounts()
        let emails = Set(list.accounts.map(\.email))
        for key in ["TM_USER", "TM_DELEGATED_ADMIN", "TM_MFA", "TM_PASSKEY", "TM_DISABLED", "TM_DRIVE", "TM_NODRIVE"] {
            let email = try environment.value("\(key)_EMAIL")
            #expect(emails.contains(email), "\(email) in the account list")
        }
        #expect(list.seats.used >= list.accounts.count - 1)
        let disabled = try #require(list.accounts.first { $0.email == (try? environment.value("TM_DISABLED_EMAIL")) })
        #expect(disabled.disabled)
        let admin = try #require(list.accounts.first { $0.email == (try? environment.value("TM_ADMIN_EMAIL")) })
        #expect(admin.isPrimaryAdmin && admin.role == .admin)
    }

    @Test func accountDetailAndItsMailboxes() async throws {
        let id = try environment.value("TM_USER_ID")
        let detail = try await api.account(id: id)
        #expect(detail.email == (try environment.value("TM_USER_EMAIL")) && detail.editable && detail.passwordSet)
        let passkey = try await api.account(id: try environment.value("TM_PASSKEY_ID"))
        #expect(!passkey.passwordSet)
        let mailboxes = try await api.accountMailboxes(id: id)
        #expect(mailboxes.contains { $0.id == (try? environment.value("TM_USER_MAILBOX_ID")) && $0.type == .personal })
    }

    /// Creating an account (and a mailbox below) sets up routing at Cloudflare, which a local server has no credentials for:
    /// the server answers 502, so the create calls are checked for that mapping and the other account calls use a fixture account.
    @Test func creatingAnAccountOrMailboxNeedsCloudflare() async throws {
        let domain = try environment.value("TM_DOMAIN_MAIN_ID")
        let account = await #expect(throws: APIError.self) {
            _ = try await api.createAccount(AdminAccountCreate(username: uniqueName("contract"), domainID: domain, password: "contract-password-1"))
        }
        guard case .other(.server(status: 502, _))? = account else {
            Issue.record("expected 502 without Cloudflare, got \(String(describing: account))")
            return
        }
        let mailbox = await #expect(throws: APIError.self) {
            _ = try await api.createMailbox(AdminMailboxCreate(domainID: domain, localPart: uniqueName("box")))
        }
        guard case .other(.server(status: 502, _))? = mailbox else {
            Issue.record("expected 502 without Cloudflare, got \(String(describing: mailbox))")
            return
        }
    }

    @Test func anAccountIsChangedDeletedAndRestored() async throws {
        let id = try environment.value("TM_DISABLED_ID")
        let before = try await api.account(id: id)
        func update(name: String) -> AdminAccountUpdate {
            AdminAccountUpdate(
                name: name, role: before.role, disabled: before.disabled, canManageMailboxes: before.canManageMailboxes,
                driveEnabled: before.driveEnabled)
        }
        try await api.updateAccount(id: id, update(name: "Contract Renamed"))
        #expect(try await api.account(id: id).name == "Contract Renamed")
        try await api.updateAccount(id: id, update(name: before.name))

        #expect(try await api.deleteAccounts(ids: [id]) == 1)
        let again = await #expect(throws: APIError.self) { _ = try await api.deleteAccounts(ids: [id]) }
        #expect(again.isConflict)
        try await api.restoreAccount(id: id)
        let notDeleted = await #expect(throws: APIError.self) { try await api.restoreAccount(id: id) }
        #expect(notDeleted.isConflict)
        // Restoring enables the account, so the fixture's own state (disabled) is put back.
        #expect(try await api.account(id: id).disabled == false)
        try await api.updateAccount(id: id, update(name: before.name))
        #expect(try await api.account(id: id).disabled == before.disabled)
    }

    @Test func stepUpTokensGateThePasswordResetAndTheRecoveryLink() async throws {
        let admin = try await ContractSession.shared.adminClient()
        let password = try environment.value("TM_ADMIN_PASSWORD")
        let code = try #require(TOTP.code(secret: try environment.value("TM_ADMIN_TOTP_SECRET")))
        let target = try environment.value("TM_DRIVE_ID")

        // Without a grant the recovery link is refused and nothing changes.
        let refused = await #expect(throws: APIError.self) { _ = try await api.recoveryLink(id: target, stepUpToken: "contract-made-up") }
        guard case .unauthorized? = refused else {
            Issue.record("a made-up step-up token must be refused with 401, got \(String(describing: refused))")
            return
        }
        let grant = try await admin.me.stepUp(password: password, code: code, action: .recoveryLink, targetUserID: target)
        let link = try await api.recoveryLink(id: target, stepUpToken: grant)
        #expect(link.link.absoluteString.hasPrefix("http") && link.expiresInMinutes == 30)
        // A grant is single use.
        let reused = await #expect(throws: APIError.self) { _ = try await api.recoveryLink(id: target, stepUpToken: grant) }
        #expect(reused != nil)

        // A passkey-only account has no password to reset: the recovery link is the way.
        let passkey = try environment.value("TM_PASSKEY_ID")
        let resetGrant = try await admin.me.stepUp(password: password, code: code, action: .passwordReset, targetUserID: passkey)
        let detail = try await api.account(id: passkey)
        let passkeyReset = await #expect(throws: APIError.self) {
            try await api.updateAccount(
                id: passkey,
                AdminAccountUpdate(
                    name: detail.name, role: detail.role, disabled: detail.disabled, canManageMailboxes: detail.canManageMailboxes,
                    password: "contract-password-2", stepUpToken: resetGrant))
        }
        guard case .conflict(_, let code)? = passkeyReset else {
            Issue.record("expected 409 passkey_only_password, got \(String(describing: passkeyReset))")
            return
        }
        #expect(code == "passkey_only_password")

        await #expect(throws: AdminSessionError.passwordIncorrect) {
            _ = try await admin.me.stepUp(password: "wrong", code: code, action: .recoveryLink, targetUserID: target)
        }
    }

    @Test func aMailboxHasSettingsStorageOwnershipAndAliases() async throws {
        let id = try environment.value("TM_SHARED_READ_ONLY_ID")
        let domain = try environment.value("TM_DOMAIN_MAIN_ID")
        let settings = try await api.mailbox(id: id)
        #expect(settings.hostname == "native.test" && settings.type == "shared")
        let changed = try await api.updateMailbox(id: id, AdminMailboxUpdate(displayName: .set("Renamed Box"), dailySendLimit: .set(50)))
        #expect(changed.displayName == "Renamed Box")
        _ = try await api.updateMailbox(id: id, AdminMailboxUpdate(displayName: settings.displayName.map { .set($0) } ?? .clear, dailySendLimit: .clear))
        let storage = try await api.storage(mailboxID: id)
        #expect(storage.canEditLimits && storage.own.dailySendLimit == nil)
        _ = try await api.storage(mailboxID: id, detail: true)

        let ownership = try await api.ownership(mailboxID: id)
        let adminEmail = try environment.value("TM_ADMIN_EMAIL")
        #expect(ownership.type == .shared && ownership.ownerEmail == adminEmail)

        let aliases = try await api.aliases(mailboxID: id)
        #expect(aliases.availableDomains.contains { $0.id == domain })
        let aliasName = uniqueName("alias")
        // Adding an alias sets up routing at Cloudflare as well: a local server answers 502.
        do {
            _ = try await api.addAlias(mailboxID: id, domainID: domain, localPart: aliasName)
            Issue.record("expected 502 without Cloudflare, but the alias was added")
        } catch APIError.other(.server(status: 502, _)) {
        }
    }

    @Test func accessToASharedFixtureMailboxIsGrantedAndRevoked() async throws {
        let shared = try environment.value("TM_SHARED_FULL_ACCESS_ID")
        let guest = try environment.value("TM_NODRIVE_ID")
        let before = try await api.access(mailboxID: shared)
        #expect(before.members.contains { $0.userId == (try? environment.value("TM_USER_ID")) && $0.permission == .fullAccess })
        #expect(before.availableUsers.contains { $0.id == guest })

        try await api.grantAccess(mailboxID: shared, userID: guest, permission: .readOnly)
        #expect(try await api.access(mailboxID: shared).members.first { $0.userId == guest }?.permission == .readOnly)
        try await api.grantAccess(mailboxID: shared, userID: guest, permission: .sendAs)
        #expect(try await api.access(mailboxID: shared).members.first { $0.userId == guest }?.permission == .sendAs)
        try await api.revokeAccess(mailboxID: shared, userID: guest)
        #expect(try await api.access(mailboxID: shared).members.contains { $0.userId == guest } == false)

        let ownership = try await api.ownership(mailboxID: shared)
        #expect(ownership.type == .shared)
    }

    // MARK: Errors

    @Test func invalidInputIsRefused() async throws {
        let domain = try environment.value("TM_DOMAIN_MAIN_ID")
        let weak = await #expect(throws: APIError.self) {
            _ = try await api.createAccount(AdminAccountCreate(username: uniqueName("weak"), domainID: domain, password: "x"))
        }
        #expect(weak.isBadRequest)
        let taken = await #expect(throws: APIError.self) {
            _ = try await api.createAccount(AdminAccountCreate(username: "user", domainID: domain, password: "contract-password-1"))
        }
        #expect(taken.isConflict)
        let unknown = await #expect(throws: APIError.self) { _ = try await api.account(id: "nfx-does-not-exist") }
        #expect(unknown.isNotFound)
        let yourself = await #expect(throws: APIError.self) { _ = try await api.deleteAccounts(ids: [try environment.value("TM_ADMIN_ID")]) }
        #expect(yourself.isBadRequest)
        let key = try await ContractSession.shared.key(.admin, scopes: [])
        let token = try await ContractSession.shared.adminToken(.admin)
        let malformed = try await raw("POST", "api/v1/admin/accounts", key: key, body: "{", adminToken: token)
        #expect(malformed.status == 400)
        let primary = await #expect(throws: APIError.self) { _ = try await api.deleteAccounts(ids: [try environment.value("TM_USER_ID")], transferToID: try environment.value("TM_USER_ID")) }
        #expect(primary != nil)
    }

    @Test func aDelegatedAdminDoesNotTouchAdminAccounts() async throws {
        let delegated = try await ContractSession.shared.adminClient(.delegatedAdmin).adminUsers
        let list = try await delegated.accounts()
        #expect(list.accounts.contains { $0.email == (try? environment.value("TM_USER_EMAIL")) })
        let admin = try await delegated.account(id: try environment.value("TM_ADMIN_ID"))
        #expect(!admin.editable)
        let create = await #expect(throws: APIError.self) {
            _ = try await delegated.createAccount(
                AdminAccountCreate(username: uniqueName("root"), domainID: try environment.value("TM_DOMAIN_MAIN_ID"), password: "contract-password-1", role: .admin))
        }
        #expect(create.isForbidden)
    }

    @Test func adminUsersWithAnUnknownKeyAreUnauthorized() async throws {
        try await expectUnauthorized { try await $0.adminUsers.accounts() }
        try await expectUnauthorized { try await $0.adminUsers.account(id: "x") }
        try await expectUnauthorized { try await $0.adminUsers.mailbox(id: "x") }
    }

    @Test func adminUsersWithoutAnAdminTokenAreForbidden() async throws {
        // No token at all: the client refuses to send.
        let plain = try await ContractSession.shared.client(.admin, scopes: [])
        await #expect(throws: AdminAccessError.tokenExpiredOrMissing) { _ = try await plain.adminUsers.accounts() }
        // A token the server never issued, from an admin and from a plain user.
        let adminKey = try await ContractSession.shared.key(.admin, scopes: [])
        let bogus = try ContractSession.client(key: adminKey, adminToken: "contract-made-up-token")
        await #expect(throws: AdminAccessError.tokenExpiredOrMissing) { _ = try await bogus.adminUsers.accounts() }
        let userKey = try await ContractSession.shared.key(.user, scopes: [])
        let user = try ContractSession.client(key: userKey, adminToken: "contract-made-up-token")
        let error = await #expect(throws: (any Error).self) { _ = try await user.adminUsers.accounts() }
        #expect(isTokenRefusal(error), "a plain user: \(String(describing: error))")
    }
}

// MARK: Domains and domain routing rules

@Suite("Contract.adminDomains", .tags(.contract), .serialized, .enabled(if: ContractEnvironment.isConfigured, ContractEnvironment.skipMessage))
struct ContractAdminDomainsTests {
    private let environment: ContractEnvironment
    private let api: AdminDomainsAPI

    init() async throws {
        environment = try ContractEnvironment.required()
        api = try await ContractSession.shared.adminClient().adminDomains
    }

    @Test func domainsAreListedAndReadable() async throws {
        let list = try await api.domains()
        let main = try #require(list.domains.first { $0.id == (try? environment.value("TM_DOMAIN_MAIN_ID")) })
        #expect(main.hostname == "native.test")
        #expect(list.domains.contains { $0.hostname == "routing.test" })
        let one = try await api.domain(id: main.id)
        #expect(one.hostname == "native.test" && one.status == .active)
        let withDNS = try await api.domains(includeDNS: true)
        #expect(withDNS.dns != nil)
    }

    @Test func dnsSkippedCanBeToggled() async throws {
        let id = try environment.value("TM_DOMAIN_ROUTING_ID")
        let before = try await api.domain(id: id)
        let changed = try await api.setDNSSkipped(domainID: id, !before.dnsSkipped)
        #expect(changed.dnsSkipped == !before.dnsSkipped)
        #expect(try await api.setDNSSkipped(domainID: id, before.dnsSkipped).dnsSkipped == before.dnsSkipped)
    }

    @Test func fallbackTrackingAndBimiOfADomain() async throws {
        let id = try environment.value("TM_DOMAIN_MAIN_ID")
        _ = try await api.fallback(domainID: id)
        _ = try await api.tracking(domainID: id)
        _ = try await api.bimi(domainID: id)
        _ = try await api.sending(domainID: id)
        _ = try await api.receiving(domainID: id)
    }

    @Test func domainRoutingRulesFollowTheFixtureAndCanBeChanged() async throws {
        let domain = try environment.value("TM_DOMAIN_ROUTING_ID")
        #expect(try await api.routingDomains().contains { $0.id == domain })
        let rules = try await api.routingRules(domainID: domain)
        #expect(rules.rules.count >= 4)
        #expect(rules.rules.map(\.priority) == rules.rules.map(\.priority).sorted(by: >))
        let catchAll = try #require(rules.rules.first { $0.id == (try? environment.value("TM_ROUTING_CATCHALL_RULE_ID")) })
        #expect(catchAll.matchValue == "*" && catchAll.action == .store)
        #expect(rules.rules.contains { $0.action == .reject } && rules.rules.contains { $0.action == .forward })
        let target = try #require(rules.mailboxes.first)

        let value = uniqueName("rule")
        let input = DomainRoutingRuleInput(
            domainID: domain, name: "Contract", matchField: .recipient, matchOperator: .startsWith, matchValue: value, action: .store,
            mailboxID: target.id, priority: 10)
        let id = try await api.createRoutingRule(input)
        #expect(try await api.routingRules(domainID: domain).rules.contains { $0.id == id && $0.matchValue == value })
        let rejected = DomainRoutingRuleInput(
            domainID: domain, name: "Contract", matchField: .recipient, matchOperator: .startsWith, matchValue: value, action: .reject,
            rejectReason: "No such user", priority: 11)
        try await api.updateRoutingRule(id: id, rejected)
        #expect(try await api.routingRules(domainID: domain).rules.first { $0.id == id }?.action == .reject)
        try await api.deleteRoutingRule(id: id)
        #expect(try await api.routingRules(domainID: domain).rules.contains { $0.id == id } == false)
    }

    @Test func invalidRulesAndBodiesAreBadRequests() async throws {
        let domain = try environment.value("TM_DOMAIN_ROUTING_ID")
        let outOfRange = await #expect(throws: APIError.self) {
            _ = try await api.createRoutingRule(DomainRoutingRuleInput(domainID: domain, matchValue: "x", action: .reject, priority: 5_000))
        }
        #expect(outOfRange.isBadRequest)
        let noMailbox = await #expect(throws: APIError.self) {
            _ = try await api.createRoutingRule(DomainRoutingRuleInput(domainID: domain, matchValue: "x", action: .store))
        }
        #expect(noMailbox.isBadRequest)
        let key = try await ContractSession.shared.key(.admin, scopes: [])
        let token = try await ContractSession.shared.adminToken(.admin)
        let malformed = try await raw("POST", "api/v1/admin/domains/check", key: key, body: "{", adminToken: token)
        #expect(malformed.status == 400)
        let id = try environment.value("TM_DOMAIN_MAIN_ID")
        let credential = try await raw("PUT", "api/v1/admin/domains/\(id)/sending", key: key, body: #"{"provider":"resend","apiKey":"re_x"}"#, adminToken: token)
        #expect(credential.status == 400)
        #expect(String(decoding: credential.body, as: UTF8.self).contains("credentials_web_only"))
    }

    @Test func unknownDomainsAndRulesAreNotFound() async throws {
        let unknown = await #expect(throws: APIError.self) { _ = try await api.domain(id: "nfx-does-not-exist") }
        #expect(unknown.isNotFound)
        let rule = await #expect(throws: APIError.self) { try await api.deleteRoutingRule(id: "nfx-does-not-exist") }
        #expect(rule.isNotFound)
    }

    @Test func adminDomainsWithAnUnknownKeyAreUnauthorized() async throws {
        try await expectUnauthorized { try await $0.adminDomains.domains() }
        try await expectUnauthorized { try await $0.adminDomains.routingDomains() }
    }

    @Test func adminDomainsNeedTheDomainsScopeInTheToken() async throws {
        // The delegated admin's token lists `admin:users` only.
        let delegated = try await ContractSession.shared.adminClient(.delegatedAdmin)
        let error = await #expect(throws: (any Error).self) { _ = try await delegated.adminDomains.domains() }
        #expect(isTokenRefusal(error), "delegated admin on domains: \(String(describing: error))")
        let rules = await #expect(throws: (any Error).self) { _ = try await delegated.adminDomains.routingDomains() }
        #expect(isTokenRefusal(rules), "delegated admin on routing rules: \(String(describing: rules))")
        let plain = try await ContractSession.shared.client(.admin, scopes: [])
        await #expect(throws: AdminAccessError.tokenExpiredOrMissing) { _ = try await plain.adminDomains.domains() }
    }
}

// MARK: System

@Suite("Contract.adminSystem", .tags(.contract), .serialized, .enabled(if: ContractEnvironment.isConfigured, ContractEnvironment.skipMessage))
struct ContractAdminSystemTests {
    private let environment: ContractEnvironment
    private let api: AdminSystemAPI

    init() async throws {
        environment = try ContractEnvironment.required()
        api = try await ContractSession.shared.adminClient().adminSystem
    }

    @Test func generalSettingsRoundTrip() async throws {
        let before = try await api.general()
        #expect(before.outboundAttachmentMaxMb > 0)
        let changed = try await api.updateGeneral(GeneralSettingsUpdate(defaultMailboxDailySendLimit: .set(123)))
        #expect(changed.defaultMailboxDailySendLimit == 123)
        let restored = try await api.updateGeneral(
            GeneralSettingsUpdate(defaultMailboxDailySendLimit: before.defaultMailboxDailySendLimit.map { .set($0) } ?? .clear))
        #expect(restored == before)
    }

    @Test func providersUsageAndBillingDay() async throws {
        let providers = try await api.providers()
        #expect(Set(providers.map(\.provider)).isSuperset(of: [.cloudflare, .resend, .ses]))
        let limit = try await api.setProviderLimit(provider: .resend, ProviderLimit(daily: 100, monthly: 2_000))
        #expect(limit?.limit == ProviderLimit(daily: 100, monthly: 2_000))
        _ = try await api.setProviderLimit(provider: .resend, ProviderLimit(daily: nil, monthly: nil))

        // The server sends `billing.elapsedDays` and the curves' `day` as fractions (23.62...); the client reads them as Int.
        await withKnownIssue("GET /api/v1/admin/system/usage: fractional elapsedDays does not decode into UsageOverview") {
            let usage = try await api.usage()
            #expect((1...28).contains(usage.billing.day))
        }
        #expect(try await api.setBillingDay(7) == 7)
    }

    @Test func aiUsageAuditLogsAndActivityPage() async throws {
        let ai = try await api.aiUsage()
        #expect(ai.totals.requests >= 0)
        let audit = try await api.auditLogs(limit: 5)
        #expect(audit.count <= 5)
        let page = try await api.auditLogs(limit: 1, offset: 1)
        #expect(page.count <= 1)
        if audit.count > 1 { #expect(page.first?.id == audit[1].id) }
        let activity = try await api.activity(limit: 5)
        #expect(activity.count <= 5)
    }

    @Test func aWebhookIsCreatedChangedAndDeleted() async throws {
        let created = try await api.createWebhook(
            WebhookCreate(url: "https://webhooks.example.com/\(uniqueName("hook"))", events: [.messageInbound], description: "Contract"))
        #expect(!created.secret.isEmpty && created.events == [.messageInbound])
        #expect(try await api.webhooks().contains { $0.id == created.id })
        let detail = try await api.webhook(id: created.id)
        #expect(detail.id == created.id)
        let rotated = try await api.updateWebhook(id: created.id, WebhookUpdate(events: [.messageInbound, .messageFailed], rotateSecret: true))
        #expect(rotated != nil && rotated != created.secret)
        #expect(try await api.webhookDeliveries(id: created.id).isEmpty)
        try await api.deleteWebhook(id: created.id)
        let gone = await #expect(throws: APIError.self) { _ = try await api.webhook(id: created.id) }
        #expect(gone.isNotFound)
    }

    @Test func backupsAndBranding() async throws {
        let overview = try await api.backups()
        #expect(overview.settings?.retentionDays ?? 0 > 0)
        let branding = try await api.branding()
        #expect(!branding.appName.isEmpty)
        let unknown = await #expect(throws: APIError.self) { try await api.deleteBackup(id: "nfx-does-not-exist") }
        #expect(unknown.isNotFound)
    }

    @Test func invalidValuesAreBadRequests() async throws {
        let empty = await #expect(throws: APIError.self) { _ = try await api.updateGeneral(GeneralSettingsUpdate()) }
        #expect(empty.isBadRequest)
        let day = await #expect(throws: APIError.self) { _ = try await api.setBillingDay(31) }
        #expect(day.isBadRequest)
        let page = await #expect(throws: APIError.self) { _ = try await api.aiUsage(page: 0) }
        #expect(page.isBadRequest)
        let limit = await #expect(throws: APIError.self) { _ = try await api.setProviderLimit(provider: .resend, ProviderLimit(daily: -5, monthly: nil)) }
        #expect(limit.isBadRequest)
        let insecure = await #expect(throws: APIError.self) {
            _ = try await api.createWebhook(WebhookCreate(url: "http://localhost/hook", events: [.messageInbound]))
        }
        #expect(insecure.isBadRequest)
        let key = try await ContractSession.shared.key(.admin, scopes: [])
        let token = try await ContractSession.shared.adminToken(.admin)
        let malformed = try await raw("PUT", "api/v1/admin/system/general", key: key, body: "{", adminToken: token)
        #expect(malformed.status == 400)
        let credentials = try await raw("PUT", "api/v1/admin/system/providers/resend", key: key, body: #"{"credentials":{"apiKey":"re_x"}}"#, adminToken: token)
        #expect(credentials.status == 400)
        let notNative = try await raw("GET", "api/v1/admin/system/backups/does-not-exist/download", key: key, adminToken: token)
        #expect(notNative.status == 404 || notNative.status == 405)
    }

    @Test func adminSystemWithAnUnknownKeyIsUnauthorized() async throws {
        try await expectUnauthorized { try await $0.adminSystem.general() }
        try await expectUnauthorized { try await $0.adminSystem.webhooks() }
    }

    @Test func adminSystemIsForTheLimitedToThePrimaryAdmin() async throws {
        let delegated = try await ContractSession.shared.adminClient(.delegatedAdmin)
        let error = await #expect(throws: (any Error).self) { _ = try await delegated.adminSystem.general() }
        #expect(isTokenRefusal(error), "delegated admin on system: \(String(describing: error))")
        let plain = try await ContractSession.shared.client(.admin, scopes: [])
        await #expect(throws: AdminAccessError.tokenExpiredOrMissing) { _ = try await plain.adminSystem.general() }
        let userKey = try await ContractSession.shared.key(.user, scopes: [])
        let user = try ContractSession.client(key: userKey, adminToken: "contract-made-up-token")
        let plainUser = await #expect(throws: (any Error).self) { _ = try await user.adminSystem.general() }
        #expect(isTokenRefusal(plainUser), "a plain user on system: \(String(describing: plainUser))")
    }
}
