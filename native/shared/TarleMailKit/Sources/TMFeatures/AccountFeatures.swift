import TMModel

/// Which parts of the app an account can use, from the kind of key and the scopes it holds (plans/05, section 3).
/// An app password (`legacy`) is mail only: no extras, settings, contacts, Drive or administration.
public struct AccountFeatures: Sendable, Equatable {
    public enum Scope {
        public static let jmap = "jmap"
        public static let extras = "mail:extras"
        public static let settings = "settings"
        public static let contacts = "contacts"
        public static let drive = "drive"
        public static let agent = "agent"
    }

    public var mail: Bool
    /// Snooze, scheduled send, follow-ups, templates, notes (`mail:extras`).
    public var extras: Bool
    /// Server-side settings, signatures and the remote-content decision (`settings`).
    public var settings: Bool
    public var contacts: Bool
    public var drive: Bool
    /// The assistant: chat, review and send of its drafts, dictation, rewrite, auto-drafts (`agent`). Keys from before
    /// the assistant lack the scope; the account signs in again to get it.
    public var agent: Bool
    public var adminUsers: Bool
    public var adminDomains: Bool
    public var adminSystem: Bool

    /// Administration is a step-up area: the key never carries `admin:*`, so these only say that the account's role
    /// may ask for an admin token.
    public var admin: Bool { adminUsers || adminDomains || adminSystem }

    public var isMailOnly: Bool { !(extras || settings || contacts || drive || agent || admin) }

    public static let mailOnly = AccountFeatures(keyKind: .legacy, scopes: [Scope.jmap])

    public init(
        keyKind: KeyKind, scopes: Set<String>, driveEnabled: Bool = false, role: UserRole = .user,
        isPrimaryAdmin: Bool = false, canManageUsers: Bool = false, canManageDomains: Bool = false
    ) {
        mail = scopes.contains(Scope.jmap) || keyKind == .legacy
        // Whatever a legacy key claims, the server only lets it use JMAP.
        let device = keyKind == .device
        extras = device && scopes.contains(Scope.extras)
        settings = device && scopes.contains(Scope.settings)
        contacts = device && scopes.contains(Scope.contacts)
        drive = device && driveEnabled && scopes.contains(Scope.drive)
        agent = device && scopes.contains(Scope.agent)
        let admin = device && role == .admin
        adminUsers = admin && (isPrimaryAdmin || canManageUsers)
        adminDomains = admin && (isPrimaryAdmin || canManageDomains)
        adminSystem = admin && isPrimaryAdmin
    }
}
