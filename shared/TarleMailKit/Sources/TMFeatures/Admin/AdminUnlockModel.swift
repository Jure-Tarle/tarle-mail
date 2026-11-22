import Foundation
import Observation
import TMServerAPI

/// Unlocking the administration with password and second-factor code, the 12-hour countdown and locking again
/// (plans/01 M9 "Sichtbarkeit" and "Entsperren", plans/02 I9). The "Verwaltung" area is offered only when
/// ``unavailable`` is nil.
@MainActor
@Observable
public final class AdminUnlockModel {
    /// Why this account has no native administration.
    public enum Unavailable: Equatable, Sendable {
        /// The profile has not been fetched yet.
        case profileUnknown
        /// An app password (or another key that is not a device key) cannot ask for an admin token.
        case appPasswordKey
        case notAdmin
        /// An admin without user, domain or system rights.
        case noAdminScopes
        /// The account has no TOTP: set it up in the web app (``WebOnlyAction/administration``).
        case totpRequired
        /// The account has no password: the web administration only.
        case passkeyOnly
    }

    public enum State: Equatable, Sendable {
        case unavailable(Unavailable)
        case locked
        case unlocking
        case unlocked
        /// The token expired, was revoked or was replaced by another sign-in.
        case relocked
    }

    /// Without a Retry-After header a rate limit is assumed to last this long.
    static let defaultRetry: TimeInterval = 60

    public let context: AdminContext
    public private(set) var isUnlocking = false
    public private(set) var problem: AdminFailure?
    /// Set after a 429: the unlock is not tried again before this time.
    public private(set) var retryAt: Date?
    private var learned: Unavailable?

    public init(context: AdminContext) {
        self.context = context
    }

    // MARK: Availability

    /// From the profile and the key; what the server says at unlock time can add to it.
    public var unavailable: Unavailable? {
        if let learned { return learned }
        let session = context.session
        guard session.account.keyKind == .device else { return .appPasswordKey }
        guard let profile = session.profile else { return .profileUnknown }
        guard profile.keyKind == .device else { return .appPasswordKey }
        guard profile.role == .admin else { return .notAdmin }
        guard session.features.admin else { return .noAdminScopes }
        guard profile.totpEnabled else { return .totpRequired }
        return nil
    }

    /// The link that goes with an ``Unavailable`` reason or a failure: nil when nothing can be done on the web.
    public var webAction: WebOnlyAction? {
        switch unavailable {
        case .totpRequired, .passkeyOnly: .administration
        default: nil
        }
    }

    public var state: State {
        if isUnlocking { return .unlocking }
        if context.isUnlocked { return .unlocked }
        if let unavailable { return .unavailable(unavailable) }
        return context.relocked ? .relocked : .locked
    }

    // MARK: Token

    public var scopes: [String] { context.adminSession?.scopes ?? [] }
    public var sections: [AdminContext.Section] { context.sections }
    public var expiresAt: Date? { context.adminSession?.expiresAt }

    /// Seconds until the token expires; nil while locked. The UI re-reads it every second (`TimelineView`).
    public func remaining(at date: Date? = nil) -> TimeInterval? {
        expiresAt.map { max(0, $0.timeIntervalSince(date ?? context.now())) }
    }

    /// Seconds until a rate-limited unlock may be tried again; nil when nothing is pending.
    public func retryRemaining(at date: Date? = nil) -> TimeInterval? {
        guard let retryAt else { return nil }
        let left = retryAt.timeIntervalSince(date ?? context.now())
        return left > 0 ? left : nil
    }

    // MARK: Actions

    /// Trades password and TOTP (or recovery) code for the admin token. The code is needed even when the account's
    /// second step is off. Returns whether the administration is unlocked now.
    @discardableResult
    public func unlock(password: String, code: String) async -> Bool {
        guard !isUnlocking, unavailable == nil else { return false }
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !password.isEmpty, !code.isEmpty else {
            problem = .invalid("Enter your password and a code.")
            return false
        }
        if retryRemaining() != nil { return false }
        isUnlocking = true
        defer { isUnlocking = false }
        let api = context.api
        switch await context.attempt({ try await api.me.startAdminSession(password: password, code: code) }) {
        case .success(let admin):
            await context.unlocked(admin)
            problem = nil
            retryAt = nil
            return true
        case .failure(let failure):
            problem = failure
            record(failure)
            return false
        }
    }

    /// Discards the token at once, here and (as far as the server can be reached) there.
    public func lock() async {
        let token = context.adminSession?.token
        await context.lock()
        problem = nil
        guard let token else { return }
        // The token is already gone locally; it expires on its own on the server if this does not get through.
        _ = try? await context.api.me.endAdminSession(token: token)
    }

    /// Relocks when the expiry has passed. Returns whether it did.
    @discardableResult
    public func checkExpiry() -> Bool {
        context.checkExpiry()
    }

    /// Runs until the token expires, then relocks; start it with the unlocked area and cancel it when that closes.
    public func watchExpiry() async {
        await context.watchExpiry()
    }

    public func clearProblem() {
        problem = nil
    }

    private func record(_ failure: AdminFailure) {
        guard case .session(let error) = failure else { return }
        switch error {
        case .rateLimited(let retryAfter):
            retryAt = context.now().addingTimeInterval(retryAfter.map(Self.seconds) ?? Self.defaultRetry)
        case .totpRequired: learned = .totpRequired
        case .passkeyOnly: learned = .passkeyOnly
        case .deviceKeyRequired: learned = .appPasswordKey
        case .adminRequired: learned = .notAdmin
        case .noAdminScopes: learned = .noAdminScopes
        default: break
        }
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}
