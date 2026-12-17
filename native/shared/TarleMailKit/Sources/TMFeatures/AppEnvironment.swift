import Foundation
import Observation
import Synchronization
import TMAuth
import TMJMAP
import TMModel
import TMNetworking
import TMServerAPI
import TMStore
import TMSync

/// The accounts the app knows, kept apart from their keys. Holds no secret.
public protocol AccountRegistry: Sendable {
    func load() throws -> [Account]
    func save(_ accounts: [Account]) throws
}

/// ``AccountRegistry`` in a JSON file, for example in the app group container.
public struct FileAccountRegistry: AccountRegistry {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() throws -> [Account] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        return try JSONDecoder().decode([Account].self, from: Data(contentsOf: fileURL))
    }

    public func save(_ accounts: [Account]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(accounts).write(to: fileURL, options: .atomic)
    }
}

/// For tests and previews.
public final class InMemoryAccountRegistry: AccountRegistry {
    private let items = Mutex<[Account]>([])

    public init(_ accounts: [Account] = []) {
        items.withLock { $0 = accounts }
    }

    public func load() throws -> [Account] { items.withLock { $0 } }
    public func save(_ accounts: [Account]) throws { items.withLock { $0 = accounts } }
}

/// What the app injects: where files live, the network seams, the secret store, and how the per-account services
/// are built (``liveServices(_:)`` by default).
public struct AppEnvironmentConfiguration: Sendable {
    public typealias ServicesFactory = @Sendable (_ account: Account, _ credential: AccountCredential, _ directory: URL) throws -> AccountServices

    /// Account databases live in `<container>/accounts/<id>/`.
    public var container: URL
    public var http: any HTTPClient
    public var authTransport: any AuthTransport
    public var credentials: any CredentialStore
    public var registry: any AccountRegistry
    public var network: (any NetworkMonitor)?
    /// TMPush's `DELETE /api/mobile/push`; runs first on sign-out, while the key is still valid.
    public var unregisterPush: @Sendable (AccountCredential) async -> Void
    public var undoSendDelay: Duration
    public var makeServices: ServicesFactory?

    public init(
        container: URL, http: any HTTPClient, authTransport: any AuthTransport, credentials: any CredentialStore,
        registry: (any AccountRegistry)? = nil, network: (any NetworkMonitor)? = nil,
        unregisterPush: @escaping @Sendable (AccountCredential) async -> Void = { _ in },
        undoSendDelay: Duration = .seconds(10), makeServices: ServicesFactory? = nil
    ) {
        self.container = container
        self.http = http
        self.authTransport = authTransport
        self.credentials = credentials
        self.registry = registry ?? FileAccountRegistry(fileURL: container.appending(path: "accounts.json"))
        self.network = network
        self.unregisterPush = unregisterPush
        self.undoSendDelay = undoSendDelay
        self.makeServices = makeServices
    }

    /// Directory of one account. The id comes from the server, so it is escaped to a single path component.
    public func directory(for id: AccountID) -> URL {
        let name = id.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "account"
        return container.appending(path: "accounts").appending(path: name.isEmpty ? "account" : name)
    }

    /// The real stack: database in the account directory, JMAP client, sync engine and outbox wired together
    /// (the engine reconciles failed outbox items), `/api/v1` client.
    public func liveServices(_ account: Account, _ credential: AccountCredential, _ directory: URL) throws -> AccountServices {
        let store = try AccountStore(directory: directory)
        let jmap = JMAPClient(serverURL: credential.serverURL, credential: credential.bearer, http: http)
        let service = JMAPMailService(client: jmap)
        let engine = SyncEngine(store: store, service: service, network: network)
        let permissions = PermissionBook()
        let outbox = OutboxProcessor(
            store: store, service: service, reconciler: engine, configuration: OutboxConfiguration(undoDelay: undoSendDelay),
            permissions: permissions, network: network)
        let api = ServerAPIClient(baseURL: credential.serverURL, credential: credential.bearer, http: http)
        return AccountServices(
            store: store, engine: engine, outbox: outbox, backend: JMAPMailBackend(client: jmap), api: api, http: http,
            permissions: permissions)
    }
}

/// Why a sign-in could not be completed after the server accepted the key.
public enum SignInError: Error, Equatable, Sendable {
    /// `GET /api/v1/me` failed; nothing was stored.
    case profile(LoadFailure)
    /// The key is of a kind the apps do not support (for example an MCP key).
    case unsupportedKey
}

/// The signed-in accounts and their sessions. The app holds one and puts it in the SwiftUI environment.
@MainActor
@Observable
public final class AppEnvironment {
    public let configuration: AppEnvironmentConfiguration
    public private(set) var sessions: [AccountSession] = []
    public var activeAccountID: AccountID?
    /// Runs on sign-out, after the key is gone and before the account's files are deleted. The app stops what writes
    /// for the account (Drive transfers, open composers) and removes data it keeps outside the account directory
    /// (attachment copies, drafts, bookmarks).
    @ObservationIgnored public var onSignOut: (@MainActor (AccountID) async -> Void)?
    /// Set when restoring could not open an account (database or key problems); the others still load.
    public private(set) var restoreFailures: [AccountID: String] = [:]

    public var activeSession: AccountSession? {
        sessions.first { $0.id == activeAccountID } ?? sessions.first
    }

    public init(configuration: AppEnvironmentConfiguration) {
        self.configuration = configuration
    }

    public func session(for id: AccountID) -> AccountSession? {
        sessions.first { $0.id == id }
    }

    // MARK: Restore and sign-in

    /// Opens every registered account whose key is still in the credential store and starts it. Keys without a
    /// registry entry (the keychain outlives a reinstall) are removed first.
    public func restore() async {
        let accounts: [Account]
        do {
            accounts = try configuration.registry.load()
        } catch {
            return
        }
        removeLeftoverKeys(registered: Set(accounts.map(\.id)))
        for account in accounts where session(for: account.id) == nil {
            do {
                guard let credential = try configuration.credentials.load(for: account.id) else {
                    restoreFailures[account.id] = "Key missing"
                    continue
                }
                let session = try makeSession(account, credential)
                sessions.append(session)
                await session.start()
            } catch {
                restoreFailures[account.id] = String(describing: error)
            }
        }
        activeAccountID = activeAccountID ?? sessions.first?.id
    }

    /// Last step of every sign-in path: asks the server who the key belongs to (`GET /api/v1/me`), stores the key
    /// once, registers the account and starts its session. Nothing is stored when the server refuses the key.
    @discardableResult
    public func signIn(with credential: AccountCredential) async throws -> AccountSession {
        let api = ServerAPIClient(baseURL: credential.serverURL, credential: credential.bearer, http: configuration.http)
        let profile: TMServerAPI.MeProfile
        do {
            profile = try await api.me.profile()
        } catch {
            throw SignInError.profile(LoadFailure(error))
        }
        guard profile.keyKind != .mcp else { throw SignInError.unsupportedKey }
        let account = Account(
            id: AccountID(rawValue: profile.id), serverURL: credential.serverURL, email: profile.email,
            displayName: profile.name, keyKind: profile.keyKind == .device ? .device : .legacy, scopes: Set(profile.scopes))
        if let existing = session(for: account.id) {
            await existing.stop()
            sessions.removeAll { $0.id == account.id }
        }
        try configuration.credentials.save(credential, for: account.id)
        let session = try makeSession(account, credential)
        sessions.append(session)
        activeAccountID = account.id
        try persistRegistry()
        await session.start()
        return session
    }

    // MARK: Sign-out

    /// Device key: revoke on the server; app password: tell the caller to revoke it in the web app. Either way the
    /// push registration, the key and everything stored for the account are removed: the app's ``onSignOut`` hook
    /// first, then the database and the whole account directory (plans/01 M2.2, plans/03 section 7, S4).
    @discardableResult
    public func signOut(_ id: AccountID) async throws -> SignOutOutcome {
        guard let current = session(for: id) else { return .noCredential }
        await current.stop()
        let outcome: SignOutOutcome
        do {
            outcome = try await SignOut(
                client: configuration.http, store: configuration.credentials, unregisterPush: configuration.unregisterPush
            ).signOut(account: id)
        } catch {
            // The key could not be removed; the account stays signed in.
            await current.start()
            throw error
        }
        await onSignOut?(id)
        try? current.services.store.destroy()
        // Whatever else the account directory holds (queues, staged files) goes too; `destroy` leaves it when not empty.
        try? FileManager.default.removeItem(at: configuration.directory(for: id))
        sessions.removeAll { $0.id == id }
        if activeAccountID == id { activeAccountID = sessions.first?.id }
        try persistRegistry()
        return outcome
    }

    // MARK: Helpers

    /// A key nobody can sign out of is a secret kept for nothing. A store that cannot be read or written is left alone.
    private func removeLeftoverKeys(registered: Set<AccountID>) {
        guard let stored = try? configuration.credentials.allAccounts() else { return }
        for id in stored where !registered.contains(id) && session(for: id) == nil {
            try? configuration.credentials.delete(for: id)
        }
    }

    private func makeSession(_ account: Account, _ credential: AccountCredential) throws -> AccountSession {
        let directory = configuration.directory(for: account.id)
        let services: AccountServices
        if let factory = configuration.makeServices {
            services = try factory(account, credential, directory)
        } else {
            services = try configuration.liveServices(account, credential, directory)
        }
        return AccountSession(account: account, credential: credential, services: services)
    }

    private func persistRegistry() throws {
        try configuration.registry.save(sessions.map(\.account))
    }
}
