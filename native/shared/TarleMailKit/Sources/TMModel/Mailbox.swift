/// JMAP Mailbox `myRights`, the subset Tarle Mail reports.
public struct MailboxRights: Hashable, Codable, Sendable {
    public var mayReadItems: Bool
    public var mayAddItems: Bool
    public var mayRemoveItems: Bool
    public var maySetSeen: Bool
    public var maySetKeywords: Bool
    public var mayCreateChild: Bool
    public var mayRename: Bool
    public var mayDelete: Bool
    public var maySubmit: Bool

    public init(
        mayReadItems: Bool, mayAddItems: Bool, mayRemoveItems: Bool, maySetSeen: Bool, maySetKeywords: Bool,
        mayCreateChild: Bool, mayRename: Bool, mayDelete: Bool, maySubmit: Bool
    ) {
        self.mayReadItems = mayReadItems
        self.mayAddItems = mayAddItems
        self.mayRemoveItems = mayRemoveItems
        self.maySetSeen = maySetSeen
        self.maySetKeywords = maySetKeywords
        self.mayCreateChild = mayCreateChild
        self.mayRename = mayRename
        self.mayDelete = mayDelete
        self.maySubmit = maySubmit
    }
}

/// A JMAP Mailbox: the account root, a system folder or a user folder.
/// `id` is the string form of a ``MailboxRef``.
public struct Mailbox: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var parentId: String?
    public var role: SystemRole?
    public var sortOrder: Int
    public var totalEmails: Int
    public var unreadEmails: Int
    public var myRights: MailboxRights

    public init(
        id: String, name: String, parentId: String? = nil, role: SystemRole? = nil, sortOrder: Int,
        totalEmails: Int, unreadEmails: Int, myRights: MailboxRights
    ) {
        self.id = id
        self.name = name
        self.parentId = parentId
        self.role = role
        self.sortOrder = sortOrder
        self.totalEmails = totalEmails
        self.unreadEmails = unreadEmails
        self.myRights = myRights
    }
}
