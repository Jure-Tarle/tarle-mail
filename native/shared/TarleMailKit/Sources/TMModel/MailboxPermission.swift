/// Access level on a Tarle Mail mailbox, ordered `readOnly < sendOnBehalf < sendAs < fullAccess`
/// (`src/lib/mailboxes/access.ts`). Raw values are the server's strings.
public enum MailboxPermission: String, CaseIterable, Hashable, Codable, Sendable, Comparable {
    case readOnly = "read_only"
    case sendOnBehalf = "send_on_behalf"
    case sendAs = "send_as"
    case fullAccess = "full_access"

    public var rank: Int {
        switch self {
        case .readOnly: 1
        case .sendOnBehalf: 2
        case .sendAs: 3
        case .fullAccess: 4
        }
    }

    public static func < (lhs: MailboxPermission, rhs: MailboxPermission) -> Bool {
        lhs.rank < rhs.rank
    }

    public var canRead: Bool { self >= .readOnly }
    /// Sending on behalf or as the mailbox.
    public var canSend: Bool { self >= .sendOnBehalf }
    public var canSendAs: Bool { self >= .sendAs }
    public var canManage: Bool { self >= .fullAccess }
}

public enum MailboxType: String, Hashable, Codable, Sendable {
    case personal
    case shared
}

/// A Tarle Mail mailbox the signed-in user can open, with the user's level of access.
public struct AccessibleMailbox: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var displayName: String?
    public var permission: MailboxPermission
    public var type: MailboxType
    public var isPrimary: Bool

    public init(id: String, displayName: String? = nil, permission: MailboxPermission, type: MailboxType, isPrimary: Bool) {
        self.id = id
        self.displayName = displayName
        self.permission = permission
        self.type = type
        self.isPrimary = isPrimary
    }
}
