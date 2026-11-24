import AppKit
import Foundation
import SwiftUI
import Synchronization
import Testing
import TMFeatures
import TMModel
import TMServerAPI
@testable import TarleMail

/// A clock the test moves: the admin token's expiry and the sleep until it are driven by it.
final class AdminTestClock: Sendable {
    private let offset = Mutex<TimeInterval>(0)

    var now: Date { Date().addingTimeInterval(offset.withLock { $0 }) }

    func advance(by seconds: TimeInterval) {
        offset.withLock { $0 += seconds }
    }

    /// Sleeps until the clock was moved by `seconds` or more, like a real sleep until the expiry.
    func sleep(until seconds: TimeInterval) async throws {
        while offset.withLock({ $0 }) < seconds { try await Task.sleep(for: .milliseconds(5)) }
    }
}

/// The administration of the Mac app (plans/01 M9) on top of the fake server: the window's wiring to the shared admin
/// models, not the views.
@MainActor
@Suite("Administration")
struct AdminTests {
    struct Fixture {
        let app: AppModel
        let model: MailWindowModel
        let workspace: AdminWorkspace
        let server: FakeServer
        let clock: AdminTestClock

        var fake: FakeAdminServer { server.admin! }
    }

    private func fixture(_ variant: FakeAdminVariant?, unlocked: Bool = false) async throws -> Fixture {
        let server = FakeServer(admin: variant)
        let (app, session) = try await signedInApp(server: server)
        let clock = AdminTestClock()
        let hub = AdminHub(now: { clock.now }, sleep: { _ in try await clock.sleep(until: 12 * 3600) })
        let model = MailWindowModel(environment: app.environment, adminHub: hub)
        model.attach(to: session, restoring: .allInboxes)
        // The profile decides about the section; wait for it.
        _ = await eventually { session.profile != nil }
        model.showAdmin(.users)
        let workspace = try #require(model.admin)
        if unlocked { #expect(await workspace.performUnlock(password: "secret", code: "123456")) }
        return Fixture(app: app, model: model, workspace: workspace, server: server, clock: clock)
    }

    // MARK: Views

    /// The content and detail column of an area, as the window puts them side by side.
    private struct AreaHost: View {
        let workspace: AdminWorkspace
        let area: AdminArea
        @FocusState private var focus: MailColumn?

        var body: some View {
            HStack(spacing: 0) {
                AdminColumn(workspace: workspace, area: area, focus: $focus).frame(width: 640)
                AdminDetail(workspace: workspace, area: area).frame(width: 420)
            }
            .frame(width: 1060, height: 700)
        }
    }

    /// Puts the view into a window that is never shown, so its tasks and layout run like in the app.
    private func render(_ f: Fixture, _ area: AdminArea) -> NSWindow {
        let host = NSHostingView(rootView: AreaHost(workspace: f.workspace, area: area).environment(f.app))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return window
    }

    @Test func everyAreaRendersLoadsItsListAndShowsTheDetailOfTheSelection() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let admin = f.workspace
        var windows: [NSWindow] = []
        defer { windows.forEach { $0.close() } }

        admin.selectedUserID = "u-grace"
        windows.append(render(f, .users))
        #expect(await eventually { admin.users.state == .loaded && admin.users.detail?.id == "u-grace" })
        admin.usersSheet = .create
        admin.usersSheet = nil

        admin.selectedMailboxID = "ab-support"
        windows.append(render(f, .mailboxes))
        #expect(await eventually { admin.mailboxes.state == .loaded && admin.mailboxes.detail?.settings.id == "ab-support" })

        admin.selectedDomainID = "d1"
        windows.append(render(f, .domains))
        #expect(await eventually { admin.domains.state == .loaded && admin.domains.detail?.domain.id == "d1" })

        admin.selectedRuleID = "r1"
        windows.append(render(f, .routing))
        #expect(await eventually { admin.domains.rulesState == .loaded && admin.domains.rules != nil })

        admin.selectedWebhookID = "wh1"
        for tab in AdminWorkspace.SystemTab.allCases {
            admin.systemTab = tab
            windows.append(render(f, .system))
        }
        #expect(await eventually { admin.system.webhooksState == .loaded && admin.system.backupsState == .loaded })
        #expect(await eventually { admin.system.usageState == .loaded && admin.system.aiUsageState == .loaded })
        #expect(await eventually { admin.system.audit.state == .loaded && admin.system.generalState == .loaded })
    }

    @Test func lockedAndForbiddenAreasRenderTheirStates() async throws {
        let locked = try await fixture(.primary)
        let window = render(locked, .users)
        #expect(locked.workspace.isUnlockSheetShown)
        window.close()
        let plain = try await fixture(nil)
        let forbidden = render(plain, .users)
        #expect(plain.workspace.gate == .forbidden)
        forbidden.close()
    }

    // MARK: Visibility (M9 Sichtbarkeit)

    @Test func theSectionIsOfferedToAnAdminWithADeviceKey() async throws {
        let f = try await fixture(.primary)
        #expect(f.workspace.isOffered)
        #expect(f.workspace.unlock.unavailable == nil)
        #expect(f.workspace.gate == .locked)
        #expect(f.model.sidebarSelection == .admin(.users))
        #expect(f.model.title == AdminArea.users.plainTitle)
    }

    @Test func theSectionIsHiddenForAnAccountThatIsNoAdminAndItsAreaSaysNoAccess() async throws {
        let f = try await fixture(nil)
        #expect(!f.workspace.isOffered)
        #expect(f.workspace.unlock.state == .unavailable(.notAdmin))
        // A direct call (restored selection, command) gets the "no access" state, never the unlock sheet.
        #expect(f.workspace.gate == .forbidden)
        #expect(!f.workspace.isUnlockSheetShown)
        #expect(f.model.showsMail == false)
    }

    @Test func theSectionIsHiddenForALegacyAppPasswordSignIn() async throws {
        let server = FakeServer(admin: .primary)
        let app = AppModel(configuration: UITesting.configuration(signedIn: false, server: server))
        await app.accounts.submitServer("mail.example.test")
        await app.accounts.submitCredentials(email: "passkey@example.test", password: "secret")
        await app.accounts.submitAppPassword("app-password-ok")
        let session = try #require(app.environment.activeSession)
        _ = await eventually { session.profile != nil }
        let workspace = AdminHub().workspace(for: session)
        #expect(!workspace.isOffered)
        #expect(workspace.unlock.state == .unavailable(.appPasswordKey))
        #expect(workspace.gate == .forbidden)
        #expect(workspace.unlock.webAction == nil)
    }

    // MARK: Unlock

    @Test func theUnlockSheetComesUpOnFirstOpenAndAWrongCodeIsRefused() async throws {
        let f = try await fixture(.primary)
        let admin = f.workspace
        #expect(admin.isUnlockSheetShown)
        #expect(admin.areas.isEmpty)

        #expect(await admin.performUnlock(password: "secret", code: "000000") == false)
        #expect(admin.unlock.problem == .session(.codeMismatch))
        #expect(admin.gate == .locked)
        #expect(admin.isUnlockSheetShown)

        #expect(await admin.performUnlock(password: "wrong", code: "123456") == false)
        #expect(admin.unlock.problem == .session(.passwordIncorrect))

        #expect(await admin.performUnlock(password: "secret", code: "123456"))
        #expect(admin.gate == .open)
        #expect(!admin.isUnlockSheetShown)
        #expect(admin.areas == [.users, .mailboxes, .domains, .routing, .system])
        #expect(admin.unlock.remaining() ?? 0 > 11 * 3600)
    }

    @Test func aRateLimitCountsDownAndBlocksTheNextTry() async throws {
        let f = try await fixture(.primary)
        let admin = f.workspace
        #expect(await admin.performUnlock(password: "limit", code: "123456") == false)
        #expect(admin.unlock.problem == .session(.rateLimited(retryAfter: .seconds(2))))
        let wait = try #require(admin.unlock.retryRemaining())
        #expect(wait > 0 && wait <= 2)
        // While the limit runs, a correct try is not even sent.
        #expect(await admin.performUnlock(password: "secret", code: "123456") == false)
        #expect(admin.gate == .locked)
    }

    @Test func theTokenExpiringRelocksAndTheSheetComesBack() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let admin = f.workspace
        #expect(admin.gate == .open)
        // The timer that waits for the expiry relocks without any call.
        f.clock.advance(by: 12 * 3600 + 5)
        #expect(await eventually { admin.unlock.state == .relocked })
        admin.stateChanged()
        #expect(admin.gate == .locked)
        #expect(admin.isUnlockSheetShown)
        #expect(admin.areas.isEmpty)
    }

    @Test func aTokenThatTheServerRevokedRelocksOnTheNextCall() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let admin = f.workspace
        f.fake.revokeTokens()
        await admin.users.load()
        #expect(admin.users.state == .failed(.relocked))
        #expect(admin.unlock.state == .relocked)
        admin.stateChanged()
        #expect(admin.isUnlockSheetShown)
        // Unlocking again brings the areas back and closes the sheet.
        #expect(await admin.performUnlock(password: "secret", code: "123456"))
        admin.stateChanged()
        #expect(admin.gate == .open)
        #expect(!admin.isUnlockSheetShown)
    }

    @Test func lockingDiscardsTheTokenAndTheLoadedData() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let admin = f.workspace
        await admin.users.load()
        #expect(!admin.users.accounts.isEmpty)
        await admin.lock()
        #expect(admin.gate == .locked)
        #expect(admin.users.accounts.isEmpty)
        #expect(admin.unlock.state == .locked)
        // Locking asked for no sheet; opening an area does.
        #expect(!admin.isUnlockSheetShown)
        f.model.showAdmin(.mailboxes)
        #expect(admin.isUnlockSheetShown)
        await admin.users.load()
        #expect(admin.users.state == .failed(.relocked))
    }

    // MARK: Users (M9.1)

    @Test func theUsersFilterAndSearchNarrowTheList() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let users = f.workspace.users
        await users.load()
        #expect(users.state == .loaded)
        #expect(users.filteredAccounts.count == 4)
        users.filter = .active
        #expect(Set(users.filteredAccounts.map(\.email)) == ["ada@example.test", "grace@example.test", "linus@example.test"])
        users.filter = .deleted
        #expect(users.filteredAccounts.map(\.email) == ["old@example.test"])
        users.filter = .disabled
        #expect(users.filteredAccounts.isEmpty)

        // Disabling an account moves it to the disabled filter.
        await users.loadDetail(id: "u-grace")
        var edit = try #require(users.detail.map(UsersAdminModel.Edit.init))
        edit.disabled = true
        #expect(await users.save(edit))
        #expect(users.filteredAccounts.map(\.email) == ["grace@example.test"])
        users.filter = .all
        users.query = "torv"
        #expect(users.filteredAccounts.map(\.name) == ["Linus Torvalds"])
    }

    @Test func creatingAnAccountPutsItInTheList() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let users = f.workspace.users
        await users.load()
        await f.workspace.domains.load(includeDNS: false)
        let domain = try #require(f.workspace.domains.domains.first { $0.status == .active })
        let password = UsersAdminModel.generatePassword()
        #expect(UsersAdminModel.passwordLengths.contains(password.count))
        let created = await users.create(username: "ken", domainID: domain.id, password: password)
        #expect(created?.email == "ken@example.test")
        #expect(users.accounts.contains { $0.email == "ken@example.test" })
        #expect(f.fake.calls.contains("create ken@example.test"))
    }

    @Test func aDelegatedAdminSeesAdminActionsDisabledWithTheirReason() async throws {
        let f = try await fixture(.delegated, unlocked: true)
        let admin = f.workspace
        #expect(admin.areas == [.users, .mailboxes, .domains, .routing])
        let users = admin.users
        await users.load()
        let linus = try #require(users.accounts.first { $0.id == "u-linus" })
        let grace = try #require(users.accounts.first { $0.id == "u-grace" })

        #expect(users.availability(of: .createAdmin, for: grace) == .disabled(.needsPrimaryAdmin))
        #expect(users.availability(of: .edit, for: linus) == .disabled(.adminAccount))
        #expect(users.availability(of: .delete, for: linus) == .disabled(.adminAccount))
        #expect(users.availability(of: .resetPassword, for: linus) == .disabled(.adminAccount))
        #expect(users.availability(of: .changeRole, for: grace) == .disabled(.needsPrimaryAdmin))
        #expect(users.availability(of: .changeAdminRights, for: grace) == .disabled(.needsPrimaryAdmin))
        #expect(users.availability(of: .edit, for: grace) == .available)
        #expect(users.availability(of: .delete, for: grace) == .available)
        // The reasons have a text of their own for every disabled action.
        #expect(AdminActionAvailability.Reason.needsPrimaryAdmin.text != AdminActionAvailability.Reason.adminAccount.text)

        // Creating an admin is refused before any request goes out.
        await admin.domains.load(includeDNS: false)
        let domain = try #require(admin.domains.domains.first)
        #expect(await users.create(username: "root2", domainID: domain.id, password: "longpassword1", role: .admin) == nil)
        #expect(users.problem == .forbidden)
        #expect(!f.fake.calls.contains { $0.hasPrefix("create") })

        // The system area is not theirs.
        #expect(!admin.system.isAvailable)
        await admin.system.loadGeneral()
        #expect(admin.system.generalState == .failed(.forbidden))
    }

    @Test func ownAndDeletedAccountsHaveNoDeleteAndDeletedOnesCanBeRestored() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let users = f.workspace.users
        await users.load()
        let ada = try #require(users.accounts.first { $0.id == "u-ada@example.test" })
        #expect(users.availability(of: .delete, for: ada) == .disabled(.ownAccount))
        let old = try #require(users.accounts.first { $0.id == "u-old" })
        #expect(users.availability(of: .delete, for: old) == .disabled(.deletedAccount))
        #expect(users.availability(of: .restore, for: old) == .available)
        #expect(await users.restore(old))
        #expect(users.accounts.first { $0.id == "u-old" }?.deletedAt == nil)
    }

    @Test func deletingAnAccountNeedsItsNameAndHandsItsDataOver() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let users = f.workspace.users
        await users.load()
        let grace = try #require(users.accounts.first { $0.id == "u-grace" })
        let linus = try #require(users.accounts.first { $0.id == "u-linus" })
        #expect(await users.delete(grace, transferTo: linus, confirmation: "grace") == false)
        #expect(users.problem == .confirmationMismatch)
        #expect(!f.fake.calls.contains { $0.hasPrefix("delete") })
        #expect(await users.delete(grace, transferTo: linus, confirmation: "Grace Hopper"))
        #expect(f.fake.calls.contains("delete u-grace transfer u-linus"))
        #expect(users.accounts.first { $0.id == "u-grace" }?.deletedAt != nil)
    }

    @Test func aPasswordResetAsksForTheStepUpFirstAndASingleUseTokenChangesIt() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let users = f.workspace.users
        await users.load()
        await users.loadDetail(id: "u-grace")

        // A wrong code stops at the step-up: nothing changed.
        #expect(await users.resetPassword(newPassword: "brand-new-pass1", adminPassword: "secret", code: "000000") == false)
        #expect(users.problem == .session(.codeMismatch))
        #expect(f.fake.calls.isEmpty)
        // The admin's own password is checked, too.
        #expect(await users.resetPassword(newPassword: "brand-new-pass1", adminPassword: "wrong", code: "123456") == false)
        #expect(users.problem == .session(.passwordIncorrect))
        #expect(f.fake.calls.isEmpty)

        #expect(await users.resetPassword(newPassword: "brand-new-pass1", adminPassword: "secret", code: "123456"))
        // The order: the step-up for exactly this change and account, then the change itself.
        #expect(f.fake.calls == ["step-up admin.password_reset u-grace", "password u-grace"])
    }

    @Test func aRecoveryLinkIsOfferedOnceAfterTheStepUp() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let users = f.workspace.users
        await users.load()
        await users.loadDetail(id: "u-grace")
        #expect(await users.createRecoveryLink(adminPassword: "secret", code: "123456"))
        #expect(users.recoveryLink?.expiresInMinutes == 30)
        #expect(f.fake.calls == ["step-up admin.recovery_link u-grace", "recovery u-grace"])
        users.dismissRecoveryLink()
        #expect(users.recoveryLink == nil)
    }

    // MARK: Mailboxes (M9.2)

    @Test func theListsCarryMailboxTypeStorageLimitsAndAccountStorage() async throws {
        let f = try await fixture(.primary, unlocked: true)
        await f.workspace.users.load()
        let storage = Dictionary(uniqueKeysWithValues: f.workspace.users.accounts.map { ($0.email, $0.storageUsedBytes) })
        #expect(storage["ada@example.test"] == 150_000_000 && storage["grace@example.test"] == 25_000_000)
        let mailboxes = f.workspace.mailboxes
        await mailboxes.load()
        let support = try #require(mailboxes.rows.first { $0.address == "support@example.test" })
        let personal = try #require(mailboxes.rows.first { $0.address == "grace@example.test" })
        #expect(support.type == .shared && personal.type == .personal)
        #expect(support.storageUsedBytes == 150_000_000 && support.storageLimitBytes == 5 * 1_073_741_824 && support.dailySendLimit == 500)
    }

    @Test func sharingAMailboxGrantsAndChangesTheRightLevel() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let mailboxes = f.workspace.mailboxes
        await mailboxes.load()
        #expect(mailboxes.rows.contains { $0.address == "support@example.test" })
        await mailboxes.loadDetail(id: "ab-support")
        let detail = try #require(mailboxes.detail)
        #expect(detail.isShared)
        #expect(mailboxes.permissionLevels == [.readOnly, .sendOnBehalf, .sendAs, .fullAccess])
        #expect(detail.access?.members.map(\.userEmail) == ["grace@example.test"])
        #expect(await mailboxes.grant(userID: "u-linus", permission: .sendAs))
        #expect(await mailboxes.grant(userID: "u-linus", permission: .fullAccess))
        let members = try #require(mailboxes.detail?.access?.members)
        #expect(members.first { $0.userEmail == "linus@example.test" }?.permission == .fullAccess)
        #expect(await mailboxes.revoke(userID: "u-grace"))
        #expect(mailboxes.detail?.access?.members.map(\.userEmail) == ["linus@example.test"])
    }

    @Test func deletingAMailboxNeedsItsAddress() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let mailboxes = f.workspace.mailboxes
        await mailboxes.load()
        let support = try #require(mailboxes.rows.first { $0.id == "ab-support" }?.mailbox)
        #expect(await mailboxes.delete(support, confirmation: "support") == false)
        #expect(mailboxes.problem == .confirmationMismatch)
        #expect(await mailboxes.delete(support, confirmation: "support@example.test"))
        #expect(!mailboxes.rows.contains { $0.id == "ab-support" })
    }

    // MARK: Domains (M9.3)

    @Test func otherMXRecordsAskBeforeTheyAreReplaced() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let domains = f.workspace.domains
        await domains.load()
        await domains.loadDetail(id: "d2")

        #expect(await domains.setSending(.cloudflare) == false)
        let prompt = try #require(domains.mxPrompt)
        #expect(prompt.conflict.records.first?.content == "aspmx.l.google.com")
        // Nothing was changed while the admin has not answered.
        #expect(!f.fake.calls.contains { $0.hasPrefix("sending") })
        #expect(domains.problem == nil)

        #expect(await domains.confirmReplaceMX())
        #expect(domains.mxPrompt == nil)
        #expect(f.fake.calls.contains("sending example.org cloudflare replaceMx"))
    }

    @Test func connectingADomainWithOtherMXRecordsCanBeCancelled() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let domains = f.workspace.domains
        await domains.load()
        #expect(await domains.connect(DomainConnect(hostname: "conflict.test")) == nil)
        guard case .connect(let request)? = domains.mxPrompt?.action else {
            Issue.record("no MX prompt: \(String(describing: domains.mxPrompt))")
            return
        }
        #expect(request.hostname == "conflict.test")
        domains.cancelMXConflict()
        #expect(domains.mxPrompt == nil)
        #expect(!f.fake.calls.contains { $0.hasPrefix("connect") })

        #expect(await domains.connect(DomainConnect(hostname: "conflict.test")) == nil)
        #expect(await domains.confirmReplaceMX())
        #expect(f.fake.calls == ["connect conflict.test replaceMx"])
        #expect(domains.domains.contains { $0.hostname == "conflict.test" })
    }

    @Test func aBIMILogoOver32KBIsRefusedBeforeTheUpload() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let domains = f.workspace.domains
        await domains.load()
        await domains.loadDetail(id: "d1")
        #expect(await domains.setBIMILogo(svg: String(repeating: "x", count: DomainsAdminModel.bimiMaxBytes + 1)) == false)
        #expect(domains.problem == .invalid("The logo is larger than 32 KB."))
        #expect(await domains.setBIMILogo(svg: "<svg xmlns=\"http://www.w3.org/2000/svg\"/>"))
        #expect(domains.detail?.bimi?.hasLogo == true)
        #expect(await domains.removeBIMILogo())
        #expect(domains.detail?.bimi?.hasLogo == false)
    }

    @Test func routingRulesAreOrderedByPriorityAndTheCatchAllStaysApart() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let domains = f.workspace.domains
        await domains.loadRoutingDomains()
        await domains.loadRules(domainID: "d1")
        #expect(domains.orderedRules.map(\.id) == ["r1"])
        #expect(domains.catchAll?.id == "r2")
        var draft = DomainsAdminModel.RuleDraft()
        draft.matchValue = "support"
        draft.mailboxID = "ab-grace"
        draft.priority = 500
        #expect(await domains.createRule(domainID: "d1", draft))
        #expect(domains.orderedRules.count == 2)
        #expect(domains.orderedRules.first?.priority == 500)
        // A catch-all that rejects needs no mailbox.
        #expect(await domains.setCatchAll(domainID: "d1", .catchAll(action: .reject, rejectReason: "Nobody here")))
        #expect(domains.catchAll?.rejectReason == "Nobody here")
    }

    // MARK: System (M9.4)

    @Test func aWebhookSecretIsShownOnceAndRotatingShowsANewOne() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let system = f.workspace.system
        await system.loadWebhooks()
        #expect(system.webhooks.count == 1)
        #expect(system.revealedSecret == nil)

        #expect(await system.createWebhook(url: "http://insecure.example.net", events: [.messageInbound]) == false)
        #expect(system.problem == .invalid("The URL must be a public https address."))

        #expect(await system.createWebhook(url: "https://hooks.example.net/new", events: [.messageInbound, .messageFailed]))
        let first = try #require(system.revealedSecret)
        #expect(first.secret.hasPrefix("whsec_new_"))
        #expect(system.webhooks.count == 2)
        // The list never carries a secret, and once it is dismissed it cannot be asked for again.
        system.dismissSecret()
        #expect(system.revealedSecret == nil)
        await system.loadWebhooks()
        #expect(system.revealedSecret == nil)

        let hook = try #require(system.webhooks.first { $0.url == "https://hooks.example.net/new" })
        #expect(await system.rotateSecret(of: hook))
        let second = try #require(system.revealedSecret)
        #expect(second.secret != first.secret)
        #expect(second.webhookID == hook.id)
        system.dismissSecret()
        #expect(system.revealedSecret == nil)
    }

    @Test func aFailedDeliveryCanBeRetried() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let system = f.workspace.system
        await system.loadWebhooks()
        let hook = try #require(system.webhooks.first)
        await system.loadDeliveries(of: hook)
        let failed = try #require(system.deliveries.first { $0.status == .failed })
        #expect(await system.retry(failed, of: hook) == .delivered)
        #expect(system.deliveries.first { $0.id == failed.id }?.status == .delivered)
        let test = await system.test(hook)
        #expect(test?.status == .delivered)
    }

    @Test func logsPageInHundreds() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let system = f.workspace.system
        await system.loadAudit()
        #expect(system.audit.entries.count == 100)
        #expect(system.audit.hasMore)
        await system.loadMoreAudit()
        #expect(system.audit.entries.count == 140)
        #expect(!system.audit.hasMore)
    }

    @Test func backupsCanBeCreatedAndDeleted() async throws {
        let f = try await fixture(.primary, unlocked: true)
        let system = f.workspace.system
        await system.loadBackups()
        #expect(system.backups?.backups.count == 1)
        let id = try #require(await system.createBackup())
        #expect(system.backups?.backups.first?.id == id)
        let created = try #require(system.backups?.backups.first)
        #expect(await system.deleteBackup(created))
        #expect(system.backups?.backups.count == 1)
    }

    @Test func webOnlyActionsLinkToTheWebAdministrationOfTheServer() async throws {
        let f = try await fixture(.primary, unlocked: true)
        for action in WebOnlyAction.allCases {
            let url = f.workspace.webURL(action)
            #expect(url.host() == UITesting.serverHost)
            #expect(url.pathComponents.dropFirst().first == action.path.first)
        }
    }
}
