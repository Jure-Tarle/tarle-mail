import Foundation
import TMModel

// MARK: Accounts

/// An account as the admin list (and create) returns it.
public struct ManagedAccount: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var email: String
    public var name: String
    public var resetEmail: String?
    public var role: UserRole
    public var isPrimaryAdmin: Bool
    public var disabled: Bool
    public var hasAvatar: Bool
    public var canManageMailboxes: Bool
    public var canManageDomains: Bool
    public var canManageUsers: Bool
    public var calendarEnabled: Bool
    public var driveEnabled: Bool
    public var createdAt: Date
    public var lastSignInAt: Date?
    /// Set for a soft-deleted account (restorable).
    public var deletedAt: Date?
    /// Mail and Drive bytes the account holds. Nil from a server that does not report it; there is no per-account limit.
    public var storageUsedBytes: Int?
}

public struct AdminAccountList: Hashable, Decodable, Sendable {
    public struct Seats: Hashable, Decodable, Sendable {
        /// Nil: the licence has no seat limit.
        public var limit: Int?
        public var used: Int
    }

    public var accounts: [ManagedAccount]
    public var seats: Seats
}

/// One account with what the signed-in admin may do with it.
public struct ManagedAccountDetail: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var email: String
    public var name: String
    public var role: UserRole
    public var isPrimaryAdmin: Bool
    public var disabled: Bool
    public var canManageMailboxes: Bool
    public var canManageDomains: Bool
    public var canManageUsers: Bool
    public var calendarEnabled: Bool
    public var driveEnabled: Bool
    public var forwardingEmail: String?
    public var canForwardEmail: Bool
    public var hasAvatar: Bool
    /// False for a passkey-only account: reset it with a recovery link, not a password.
    public var passwordSet: Bool
    /// The admin may change this account (a delegated admin cannot touch admin accounts).
    public var editable: Bool
    public var canChangeRole: Bool
    public var canTransferPrimary: Bool
}

public struct AdminAccountCreate: Hashable, Encodable, Sendable {
    public struct Alias: Hashable, Encodable, Sendable {
        public var domainId: String
        public var localPart: String

        public init(domainID: String, localPart: String) {
            self.domainId = domainID
            self.localPart = localPart
        }
    }

    public var username: String
    public var domainId: String
    public var password: String
    /// `admin` needs the primary admin (403 otherwise). The server defaults to `user`.
    public var role: UserRole?
    public var useAllDomains: Bool?
    public var aliases: [Alias]?

    public init(
        username: String, domainID: String, password: String, role: UserRole? = nil, useAllDomains: Bool? = nil,
        aliases: [Alias]? = nil
    ) {
        self.username = username
        self.domainId = domainID
        self.password = password
        self.role = role
        self.useAllDomains = useAllDomains
        self.aliases = aliases
    }
}

/// Body of `PATCH /api/v1/admin/accounts/{id}`. The server needs `name`, `role`, `disabled` and `canManageMailboxes` every
/// time, so repeat the account's current values for what does not change. A delegated admin's `role`, `canManageDomains`
/// and `canManageUsers` are ignored or refused (only the primary admin changes them).
public struct AdminAccountUpdate: Hashable, Encodable, Sendable {
    public var name: String
    public var role: UserRole
    public var disabled: Bool
    public var canManageMailboxes: Bool
    public var canManageDomains: Bool?
    public var canManageUsers: Bool?
    public var calendarEnabled: Bool?
    public var driveEnabled: Bool?
    /// An empty string clears the address. Needs a Pro or Team licence.
    public var forwardingEmail: String?
    /// A new password (8 to 128 characters): needs `stepUpToken`; every session and device key of the account is revoked.
    public var password: String?
    /// From `MeAPI.stepUp(password:code:action:targetUserID:)` with ``StepUpAction/passwordReset``.
    public var stepUpToken: String?

    public init(
        name: String, role: UserRole, disabled: Bool, canManageMailboxes: Bool, canManageDomains: Bool? = nil,
        canManageUsers: Bool? = nil, calendarEnabled: Bool? = nil, driveEnabled: Bool? = nil, forwardingEmail: String? = nil,
        password: String? = nil, stepUpToken: String? = nil
    ) {
        self.name = name
        self.role = role
        self.disabled = disabled
        self.canManageMailboxes = canManageMailboxes
        self.canManageDomains = canManageDomains
        self.canManageUsers = canManageUsers
        self.calendarEnabled = calendarEnabled
        self.driveEnabled = driveEnabled
        self.forwardingEmail = forwardingEmail
        self.password = password
        self.stepUpToken = stepUpToken
    }
}

/// A one-time passkey enrolment link for an account (30 minutes).
public struct AccountRecoveryLink: Hashable, Decodable, Sendable {
    public var link: URL
    public var expiresInMinutes: Int
}

/// A mailbox of an account, as `GET /api/v1/admin/accounts/{id}/mailboxes` lists it.
public struct AccountMailbox: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var localPart: String
    public var displayName: String?
    public var domainId: String
    public var hostname: String
    /// The fields below are nil from a server that does not report them.
    public var type: MailboxType?
    public var storageUsedBytes: Int?
    /// Effective limit after the admin default; nil with a known `storageUsedBytes` is unlimited.
    public var storageLimitBytes: Int?
    /// Effective limit per UTC day after the admin default; nil is unlimited (or not reported).
    public var dailySendLimit: Int?

    public var address: String { "\(localPart)@\(hostname)" }
}

// MARK: Mailboxes

public struct CreatedMailbox: Hashable, Decodable, Sendable, Identifiable {
    public var id: String
    public var address: String
    public var type: MailboxType
}

/// Body of `POST /api/v1/admin/mailboxes`.
public struct AdminMailboxCreate: Hashable, Encodable, Sendable {
    public var domainId: String
    public var localPart: String
    public var displayName: String?
    /// `shared` needs the Team licence. The server defaults to `personal`.
    public var type: MailboxType?
    /// Only for `personal`: an account this admin created. The server defaults to the admin.
    public var ownerUserId: String?

    public init(
        domainID: String, localPart: String, displayName: String? = nil, type: MailboxType? = nil, ownerUserID: String? = nil
    ) {
        self.domainId = domainID
        self.localPart = localPart
        self.displayName = displayName
        self.type = type
        self.ownerUserId = ownerUserID
    }
}

/// Body of `PATCH /api/v1/admin/mailboxes/{id}`: only the fields that are set are sent. The limits need the admin role.
public struct AdminMailboxUpdate: Hashable, Encodable, Sendable {
    public var displayName: FieldUpdate<String>
    public var signature: FieldUpdate<String>
    public var autoReplyEnabled: Bool?
    public var autoReplySubject: String?
    public var autoReplyBody: String?
    public var useAllDomains: Bool?
    /// `.clear` follows the default from the general settings, `.set(0)` is unlimited.
    public var storageLimitGb: FieldUpdate<Double>
    /// `.clear` follows the default from the general settings, `.set(0)` is unlimited.
    public var dailySendLimit: FieldUpdate<Int>

    public init(
        displayName: FieldUpdate<String> = .unchanged, signature: FieldUpdate<String> = .unchanged,
        autoReplyEnabled: Bool? = nil, autoReplySubject: String? = nil, autoReplyBody: String? = nil,
        useAllDomains: Bool? = nil, storageLimitGb: FieldUpdate<Double> = .unchanged,
        dailySendLimit: FieldUpdate<Int> = .unchanged
    ) {
        self.displayName = displayName
        self.signature = signature
        self.autoReplyEnabled = autoReplyEnabled
        self.autoReplySubject = autoReplySubject
        self.autoReplyBody = autoReplyBody
        self.useAllDomains = useAllDomains
        self.storageLimitGb = storageLimitGb
        self.dailySendLimit = dailySendLimit
    }

    private enum Keys: String, CodingKey {
        case displayName, signature, autoReplyEnabled, autoReplySubject, autoReplyBody, useAllDomains
        case storageLimitGb, dailySendLimit
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try Self.encode(displayName, forKey: .displayName, in: &container)
        try Self.encode(signature, forKey: .signature, in: &container)
        try container.encodeIfPresent(autoReplyEnabled, forKey: .autoReplyEnabled)
        try container.encodeIfPresent(autoReplySubject, forKey: .autoReplySubject)
        try container.encodeIfPresent(autoReplyBody, forKey: .autoReplyBody)
        try container.encodeIfPresent(useAllDomains, forKey: .useAllDomains)
        try Self.encode(storageLimitGb, forKey: .storageLimitGb, in: &container)
        try Self.encode(dailySendLimit, forKey: .dailySendLimit, in: &container)
    }

    private static func encode<Value: Encodable>(
        _ field: FieldUpdate<Value>, forKey key: Keys, in container: inout KeyedEncodingContainer<Keys>
    ) throws {
        switch field {
        case .unchanged: break
        case .set(let value): try container.encode(value, forKey: key)
        case .clear: try container.encodeNil(forKey: key)
        }
    }
}

/// Who owns a mailbox and who could.
public struct MailboxOwnership: Hashable, Decodable, Sendable {
    public struct Candidate: Hashable, Decodable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var email: String
    }

    public var type: MailboxType
    public var ownerUserId: String
    public var ownerName: String
    public var ownerEmail: String
    /// The primary mailbox of an account: its identity, it cannot be shared or moved.
    public var isPrimary: Bool
    public var canChange: Bool
    public var accounts: [Candidate]
}

/// `POST /api/v1/admin/mailboxes/{id}/ownership`.
public enum MailboxOwnerChange: Hashable, Encodable, Sendable {
    /// A team mailbox owned by the admin; a previous personal owner keeps full access.
    case shared
    /// One person's mailbox; shared access ends.
    case personal(ownerUserID: String)

    private enum Keys: String, CodingKey { case type, ownerUserId }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        switch self {
        case .shared:
            try container.encode(MailboxType.shared, forKey: .type)
        case .personal(let ownerUserID):
            try container.encode(MailboxType.personal, forKey: .type)
            try container.encode(ownerUserID, forKey: .ownerUserId)
        }
    }
}

public struct MailboxAccessList: Hashable, Decodable, Sendable {
    public struct Member: Hashable, Decodable, Sendable, Identifiable {
        public var id: String
        public var userId: String
        public var userEmail: String
        public var userName: String
        public var permission: MailboxPermission
        public var createdAt: Date
    }

    public struct Candidate: Hashable, Decodable, Sendable, Identifiable {
        public var id: String
        public var email: String
        public var name: String
        public var role: UserRole
    }

    public var members: [Member]
    /// Accounts this admin created and may share with.
    public var availableUsers: [Candidate]
}

public struct MailboxAlias: Hashable, Decodable, Sendable, Identifiable {
    public var id: String
    public var domainId: String
    public var localPart: String
    public var hostname: String
    public var createdAt: Date

    public var address: String { "\(localPart)@\(hostname)" }
}

public struct MailboxAliasList: Hashable, Decodable, Sendable {
    public struct AvailableDomain: Hashable, Decodable, Sendable, Identifiable {
        public var id: String
        public var hostname: String
    }

    public var aliases: [MailboxAlias]
    public var availableDomains: [AvailableDomain]
}

/// A mailbox's storage and send limits. Without `detail` the figures of an unlimited mailbox are 0.
public struct MailboxStorage: Hashable, Decodable, Sendable {
    /// What the mailbox itself stores; nil follows the default.
    public struct Own: Hashable, Decodable, Sendable {
        public var storageLimitBytes: Int?
        public var dailySendLimit: Int?
    }

    public struct Defaults: Hashable, Decodable, Sendable {
        public var storageBytes: Int?
        public var dailySend: Int?
    }

    public var usedBytes: Int
    /// Effective limits after the default; nil is unlimited.
    public var limitBytes: Int?
    public var dailySendLimit: Int?
    public var sentToday: Int
    public var own: Own
    public var defaults: Defaults
    public var canEditLimits: Bool
}
