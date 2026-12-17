import Foundation
import Observation
import TMModel
import TMServerAPI

/// The administration of one account: the admin token in memory and a ``ServerAPIClient`` that sends it. The account's
/// own client never carries the token, so the context builds a second one on the session's server, key and transport.
/// All admin models of the account share one context; an ``AdminAccessError`` in any of them relocks it for all.
@MainActor
@Observable
public final class AdminContext {
    /// The areas of the administration, by the scopes of the token (plans/01 M9).
    public enum Section: String, CaseIterable, Hashable, Sendable {
        case users, mailboxes, domains, routing, system
    }

    public let session: AccountSession
    public let tokens: AdminTokenStore
    public let api: ServerAPIClient
    /// The live admin session; nil while locked.
    public private(set) var adminSession: AdminSession?
    /// The token was lost (expired, revoked, replaced), as opposed to never asked for or locked by the user.
    public private(set) var relocked = false

    @ObservationIgnored let now: @Sendable () -> Date
    @ObservationIgnored let sleep: @Sendable (Duration) async throws -> Void

    public init(
        session: AccountSession,
        now: @escaping @Sendable () -> Date = { .now },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.session = session
        self.now = now
        self.sleep = sleep
        let tokens = AdminTokenStore(now: now)
        self.tokens = tokens
        api = ServerAPIClient(
            baseURL: session.services.api.baseURL, credential: session.credential.bearer, http: session.services.http,
            adminToken: tokens.tokenProvider)
    }

    public var serverURL: URL { session.account.serverURL }
    public var isUnlocked: Bool { adminSession != nil }

    /// The signed-in account is the primary administrator: only it changes admins and roles and sees the system area.
    public var isPrimaryAdmin: Bool { session.profile?.isPrimaryAdmin == true }
    public var currentUserID: String? { session.profile?.id }

    /// The areas the token's scopes open; empty while locked.
    public var sections: [Section] {
        guard let adminSession else { return [] }
        var sections: [Section] = []
        if adminSession.allows(.users) { sections += [.users, .mailboxes] }
        if adminSession.allows(.domains) { sections += [.domains, .routing] }
        if adminSession.allows(.system) { sections.append(.system) }
        return sections
    }

    public func webURL(_ action: WebOnlyAction) -> URL {
        action.url(server: serverURL)
    }

    // MARK: Lock state

    func unlocked(_ admin: AdminSession) async {
        await tokens.store(admin)
        adminSession = admin
        relocked = false
    }

    /// The user locked the administration.
    func lock() async {
        adminSession = nil
        relocked = false
        await tokens.clear()
    }

    /// The token is gone; the unlock sheet comes up again.
    func relock() {
        adminSession = nil
        relocked = true
        let tokens = tokens
        Task { await tokens.clear() }
    }

    /// Relocks when the token's expiry has passed.
    @discardableResult
    func checkExpiry() -> Bool {
        guard let adminSession, adminSession.isExpired(at: now()) else { return false }
        relock()
        return true
    }

    /// Sleeps until the token expires and relocks; returns at once when locked, ends early when cancelled.
    func watchExpiry() async {
        guard let expiry = adminSession?.expiresAt else { return }
        let remaining = expiry.timeIntervalSince(now())
        if remaining > 0 {
            do { try await sleep(.seconds(remaining)) } catch { return }
        }
        checkExpiry()
    }

    // MARK: Calls

    /// Runs one admin call and maps what it throws. A lost token relocks the whole administration.
    func attempt<T>(_ call: () async throws -> T) async -> Result<T, AdminFailure> {
        do {
            return .success(try await call())
        } catch is CancellationError {
            return .failure(.failed(String(localized: "Cancelled.")))
        } catch {
            let failure = AdminFailure(error)
            if failure == .relocked { relock() }
            return .failure(failure)
        }
    }
}
