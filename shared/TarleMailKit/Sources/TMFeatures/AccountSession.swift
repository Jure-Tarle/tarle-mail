import Foundation
import Observation
import TMAuth
import TMModel
import TMNetworking
import TMServerAPI
import TMStore
import TMSync

/// Everything one signed-in account runs on. The live set comes from ``AppEnvironment``; tests and previews build
/// their own around an in-memory store and a fake server.
public struct AccountServices: Sendable {
    public var store: AccountStore
    public var engine: SyncEngine
    public var outbox: OutboxProcessor
    public var backend: any MailBackend
    public var api: ServerAPIClient
    public var http: any HTTPClient
    /// Shared with `outbox`, which checks send rights against it.
    public var permissions: PermissionBook

    public init(
        store: AccountStore, engine: SyncEngine, outbox: OutboxProcessor, backend: any MailBackend, api: ServerAPIClient,
        http: any HTTPClient, permissions: PermissionBook
    ) {
        self.store = store
        self.engine = engine
        self.outbox = outbox
        self.backend = backend
        self.api = api
        self.http = http
        self.permissions = permissions
    }

    /// Capabilities in the mailbox `id`; `mailbox` is its cached record, nil when the cache does not know it.
    public func capabilities(of mailbox: Mailbox?, id: String) -> MailboxCapabilities {
        MailboxCapabilities(rights: mailbox?.myRights, permission: permissions.permission(for: id))
    }

    /// Capabilities in the mailbox `id`, with the rights the cache has for it.
    public func capabilities(ofMailbox id: String) async -> MailboxCapabilities {
        let mailbox = try? await store.mailboxes().first { $0.id == id }
        return capabilities(of: mailbox, id: id)
    }
}

/// One signed-in account at run time: its store, sync engine, outbox, API clients and what the key allows.
/// The feature models of the account (`MessageListModel` and the others) are built around a session.
@MainActor
@Observable
public final class AccountSession: Identifiable {
    public private(set) var account: Account
    public let services: AccountServices
    /// `GET /api/v1/me` as last fetched; nil until the first refresh worked.
    public private(set) var profile: TMServerAPI.MeProfile?
    public private(set) var profileFailure: LoadFailure?
    public private(set) var features: AccountFeatures
    public private(set) var syncStatus: SyncStatus = .idle
    public private(set) var isRunning = false

    /// The key is no longer valid: sync and the outbox stopped until the user signs in again.
    public var needsSignIn: Bool { syncStatus == .authFailed || profileFailure == .unauthorized }

    public nonisolated let id: AccountID

    let credential: AccountCredential
    @ObservationIgnored private let signal: ChangeSignal
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []

    public init(account: Account, credential: AccountCredential, services: AccountServices) {
        id = account.id
        self.account = account
        self.credential = credential
        self.services = services
        signal = ChangeSignal(store: services.store)
        features = AccountFeatures(keyKind: account.keyKind, scopes: account.scopes)
    }

    // MARK: Lifecycle

    /// Starts the outbox and the sync, and fetches the profile in the background. Safe to call twice.
    public func start() async {
        guard !isRunning else { return }
        isRunning = true
        let engine = services.engine
        let outbox = services.outbox
        // Subscribe first: a status or event that comes right after start is not replayed.
        let statuses = await engine.statusUpdates()
        let events = await outbox.events()
        tasks.append(Task { [weak self] in
            for await status in statuses {
                self?.syncStatus = status
                self?.signal.send()
            }
        })
        tasks.append(Task { [weak self] in
            for await _ in events {
                self?.signal.send()
            }
        })
        tasks.append(Task { [weak self] in
            await self?.refreshProfile()
        })
        do {
            try await outbox.start()
        } catch {
            // The queue could not be read; the sync still runs and the next start tries again.
            profileFailure = profileFailure ?? LoadFailure(error)
        }
        await engine.start()
    }

    public func stop() async {
        for task in tasks { task.cancel() }
        tasks = []
        await services.engine.stop()
        await services.outbox.stop()
        isRunning = false
    }

    /// Triggers a sync pass and waits for it (pull to refresh).
    @discardableResult
    public func refresh() async -> SyncStatus {
        await services.engine.sync()
    }

    // MARK: Profile

    /// Reloads rights and scopes from `GET /api/v1/me`. A failure keeps what was known; 401 sets ``needsSignIn``.
    public func refreshProfile() async {
        do {
            let fresh = try await services.api.me.profile()
            profile = fresh
            profileFailure = nil
            let keyKind: KeyKind = fresh.keyKind == .device ? .device : .legacy
            account.keyKind = keyKind
            account.scopes = Set(fresh.scopes)
            account.displayName = fresh.name
            features = AccountFeatures(
                keyKind: keyKind, scopes: Set(fresh.scopes), driveEnabled: fresh.driveEnabled, role: fresh.role,
                isPrimaryAdmin: fresh.isPrimaryAdmin, canManageUsers: fresh.canManageUsers,
                canManageDomains: fresh.canManageDomains)
            services.permissions.update(Dictionary(fresh.mailboxes.map { ($0.id, $0.permission) }) { _, last in last })
            signal.send()
        } catch {
            profileFailure = LoadFailure(error)
        }
    }

    // MARK: Change notifications

    /// Fires after every write to the cache, sync status, outbox event and local action, for the models to re-read it.
    public func changes() -> AsyncStream<Void> {
        signal.stream()
    }

    /// Like ``changes()``, but cache writes only count when they touch `regions`; the other triggers always fire.
    public func changes(of regions: Set<StoreRegion>) -> AsyncStream<Void> {
        signal.stream(of: regions)
    }

    /// Models call this after an action that changed the cache.
    public func notifyChanged() {
        signal.send()
    }
}
