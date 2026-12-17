import Foundation
import Observation
import SwiftUI
import TMFeatures
import TMModel
import TMServerAPI

/// The areas of the Administration section, by the scopes of the admin token (plans/01 M9).
typealias AdminArea = AdminContext.Section

extension AdminContext.Section {
    var title: LocalizedStringKey {
        switch self {
        case .users: "Users"
        case .mailboxes: "Mailboxes & Sharing"
        case .domains: "Domains"
        case .routing: "Routing Rules"
        case .system: "System"
        }
    }

    var plainTitle: String {
        switch self {
        case .users: String(localized: "Users")
        case .mailboxes: String(localized: "Mailboxes & Sharing")
        case .domains: String(localized: "Domains")
        case .routing: String(localized: "Routing Rules")
        case .system: String(localized: "System")
        }
    }

    var symbol: String {
        switch self {
        case .users: "person.2.badge.gearshape"
        case .mailboxes: "tray.2"
        case .domains: "globe"
        case .routing: "arrow.triangle.branch"
        case .system: "gearshape.2"
        }
    }
}

/// What one account's administration shows in the windows of the app: the unlock state, the four admin models and the
/// selection and sheets of the areas. One per account (see ``AdminHub``), so a second window shares the token instead of
/// replacing it on the server. The models are replaced on unlock and lock, so no data of an earlier unlock stays around.
@MainActor
@Observable
final class AdminWorkspace {
    /// What the content columns show before any list: nothing for a non-admin, the web for an account that cannot unlock
    /// natively, the unlock prompt, or the area itself.
    enum Gate: Equatable {
        case forbidden
        case needsWeb(AdminUnlockModel.Unavailable)
        case locked
        case open
    }

    enum UsersSheet: Identifiable, Equatable {
        case create
        case resetPassword
        case recoveryLink
        case delete(ManagedAccount)

        var id: String {
            switch self {
            case .create: "create"
            case .resetPassword: "resetPassword"
            case .recoveryLink: "recoveryLink"
            case .delete(let account): "delete-\(account.id)"
            }
        }
    }

    enum MailboxesSheet: Identifiable, Equatable {
        case create
        case ownership
        case delete

        var id: Self { self }
    }

    enum DomainsSheet: Identifiable, Equatable {
        case connect
        case delete(ManagedDomain)

        var id: String {
            switch self {
            case .connect: "connect"
            case .delete(let domain): "delete-\(domain.id)"
            }
        }
    }

    enum SystemTab: String, CaseIterable, Identifiable {
        case general, providers, usage, aiUsage, audit, activity, webhooks, backups

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .general: "General"
            case .providers: "Providers"
            case .usage: "Usage"
            case .aiUsage: "AI Usage"
            case .audit: "Audit Log"
            case .activity: "Activity"
            case .webhooks: "Webhooks"
            case .backups: "Backups"
            }
        }
    }

    let session: AccountSession
    let context: AdminContext
    let unlock: AdminUnlockModel
    private(set) var users: UsersAdminModel
    private(set) var mailboxes: MailboxesAdminModel
    private(set) var domains: DomainsAdminModel
    private(set) var system: SystemAdminModel

    /// The unlock sheet was asked for (the area opened while locked, or the token was lost) and not cancelled since.
    var isUnlockRequested = false

    var selectedUserID: String?
    var usersSheet: UsersSheet?
    var selectedMailboxID: String?
    var mailboxesSheet: MailboxesSheet?
    var selectedDomainID: String?
    var domainsSheet: DomainsSheet?
    var routingDomainID: String?
    var selectedRuleID: String?
    var ruleEditor: AdminRuleEditor?
    var systemTab = SystemTab.general
    var selectedWebhookID: String?
    var webhookEditor: WebhookEditorTarget?

    @ObservationIgnored private var watcher: Task<Void, Never>?

    init(session: AccountSession, now: @escaping @Sendable () -> Date = { .now }, sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.session = session
        context = AdminContext(session: session, now: now, sleep: sleep)
        unlock = AdminUnlockModel(context: context)
        users = UsersAdminModel(context: context)
        mailboxes = MailboxesAdminModel(context: context)
        domains = DomainsAdminModel(context: context)
        system = SystemAdminModel(context: context)
    }

    // MARK: Visibility

    /// Whether the sidebar offers the section: for a signed-in admin with a device key, and, with the reason and the web
    /// link, for an admin who cannot unlock natively (no authenticator code, no password). Everyone else never sees it.
    var isOffered: Bool {
        guard case .unavailable(let reason) = unlock.state else { return true }
        return reason == .totpRequired || reason == .passkeyOnly
    }

    var gate: Gate {
        switch unlock.state {
        case .unavailable(let reason):
            reason == .totpRequired || reason == .passkeyOnly ? .needsWeb(reason) : .forbidden
        case .locked, .relocked, .unlocking: .locked
        case .unlocked: .open
        }
    }

    /// The areas to list in the sidebar: those of the token while unlocked.
    var areas: [AdminArea] { unlock.sections }

    // MARK: Lock state

    /// An admin area was opened: a locked administration asks for the password and code.
    func open() {
        if gate == .locked { isUnlockRequested = true }
    }

    /// The sheet shows while it was asked for and the administration is still locked.
    var isUnlockSheetShown: Bool { isUnlockRequested && gate == .locked }

    /// A token that went away under the admin (expiry, another sign-in) brings the sheet back.
    func stateChanged() {
        switch unlock.state {
        case .relocked: isUnlockRequested = true
        case .unlocked: isUnlockRequested = false
        default: break
        }
    }

    @discardableResult
    func performUnlock(password: String, code: String) async -> Bool {
        guard await unlock.unlock(password: password, code: code) else { return false }
        resetModels()
        isUnlockRequested = false
        watcher?.cancel()
        let unlock = unlock
        watcher = Task { await unlock.watchExpiry() }
        return true
    }

    func lock() async {
        watcher?.cancel()
        watcher = nil
        await unlock.lock()
        resetModels()
        isUnlockRequested = false
    }

    private func resetModels() {
        users = UsersAdminModel(context: context)
        mailboxes = MailboxesAdminModel(context: context)
        domains = DomainsAdminModel(context: context)
        system = SystemAdminModel(context: context)
        selectedUserID = nil
        selectedMailboxID = nil
        selectedDomainID = nil
        routingDomainID = nil
        selectedRuleID = nil
        selectedWebhookID = nil
        usersSheet = nil
        mailboxesSheet = nil
        domainsSheet = nil
        ruleEditor = nil
        webhookEditor = nil
    }

    func webURL(_ action: WebOnlyAction) -> URL {
        context.webURL(action)
    }
}

/// The routing rule editor: a new rule, a rule of the domain, or its catch-all.
struct AdminRuleEditor: Identifiable, Equatable {
    enum Kind: Equatable {
        case new
        case edit(DomainRoutingRule)
        case catchAll
    }

    var kind: Kind
    var id: String {
        switch kind {
        case .new: "new"
        case .edit(let rule): rule.id
        case .catchAll: "catchAll"
        }
    }
}

enum WebhookEditorTarget: Identifiable, Equatable {
    case new
    case edit(Webhook)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let webhook): webhook.id
        }
    }
}

/// The administration of every account of the app, shared by every window.
@MainActor
final class AdminHub {
    private var accounts: [AccountID: AdminWorkspace] = [:]
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void

    init(
        now: @escaping @Sendable () -> Date = { .now },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.now = now
        self.sleep = sleep
    }

    func workspace(for session: AccountSession) -> AdminWorkspace {
        if let existing = accounts[session.id], existing.session === session { return existing }
        let workspace = AdminWorkspace(session: session, now: now, sleep: sleep)
        accounts[session.id] = workspace
        return workspace
    }
}
