import Foundation
import Observation
import SwiftUI
import TMFeatures
import TMModel
import TMServerAPI

/// The areas of the Administration tab, by the scopes of the admin token (plans/01 M9).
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

/// What one account's administration holds while the app runs: the unlock state and the four admin models. The models
/// are replaced on unlock and lock, so no data of an earlier unlock stays around.
@MainActor
@Observable
final class AdminWorkspace {
    /// What the tab shows before any list: nothing for a non-admin, the web for an account that cannot unlock natively,
    /// the unlock prompt, or the areas.
    enum Gate: Equatable {
        case forbidden
        case needsWeb(AdminUnlockModel.Unavailable)
        case locked
        case open
    }

    let session: AccountSession
    let context: AdminContext
    let unlock: AdminUnlockModel
    private(set) var users: UsersAdminModel
    private(set) var mailboxes: MailboxesAdminModel
    private(set) var domains: DomainsAdminModel
    private(set) var system: SystemAdminModel

    /// The webhook editor sheet; the tab hosts it, so the secret sheet that follows it never competes with it.
    var webhookEditor: WebhookEditorTarget?

    /// The unlock sheet was asked for (the tab opened while locked, or the token was lost) and not cancelled since.
    var isUnlockRequested = false

    @ObservationIgnored private var watcher: Task<Void, Never>?

    init(
        session: AccountSession, now: @escaping @Sendable () -> Date = { .now },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.session = session
        context = AdminContext(session: session, now: now, sleep: sleep)
        unlock = AdminUnlockModel(context: context)
        users = UsersAdminModel(context: context)
        mailboxes = MailboxesAdminModel(context: context)
        domains = DomainsAdminModel(context: context)
        system = SystemAdminModel(context: context)
    }

    // MARK: Visibility

    /// Whether the tab is offered: for a signed-in admin with a device key, and, with the reason and the web link, for
    /// an admin who cannot unlock natively (no authenticator code, no password). Everyone else never sees it.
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

    /// The areas the token opens.
    var areas: [AdminArea] { unlock.sections }

    // MARK: Lock state

    /// The tab was opened: a locked administration asks for the password and code.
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
        webhookEditor = nil
    }

    func webURL(_ action: WebOnlyAction) -> URL {
        context.webURL(action)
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

/// The administration of every account of the app.
@MainActor
@Observable
final class AdminHub {
    @ObservationIgnored private var accounts: [AccountID: AdminWorkspace] = [:]

    func workspace(for session: AccountSession) -> AdminWorkspace {
        if let existing = accounts[session.id], existing.session === session { return existing }
        let workspace = AdminWorkspace(session: session)
        accounts[session.id] = workspace
        return workspace
    }
}
