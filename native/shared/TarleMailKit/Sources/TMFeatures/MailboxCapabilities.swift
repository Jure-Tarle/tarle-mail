import Foundation
import Synchronization
import TMModel
import TMSync

extension MailboxRef {
    /// The Tarle Mail mailbox the reference belongs to.
    public var ownerMailboxId: String {
        switch self {
        case .account(let mailboxId), .role(let mailboxId, _), .folder(let mailboxId, _): mailboxId
        }
    }

    /// Owner of a JMAP mailbox id; the id itself when it does not parse.
    public static func owner(of encoded: String) -> String {
        MailboxRef(encoded: encoded)?.ownerMailboxId ?? encoded
    }
}

/// What the signed-in user may do in one mailbox. Combines the JMAP rights the sync cached with the permission
/// from `GET /api/v1/me`; the server checks again and its 403 shows as an error (plans/03 section 5, rule 4).
public struct MailboxCapabilities: Equatable, Sendable {
    public var permission: MailboxPermission?
    public var canMarkRead: Bool
    public var canFlag: Bool
    /// Moving out of the mailbox: archive, spam, move.
    public var canMove: Bool
    public var canDelete: Bool
    public var canSend: Bool

    public static let none = MailboxCapabilities(
        permission: nil, canMarkRead: false, canFlag: false, canMove: false, canDelete: false, canSend: false)

    public init(permission: MailboxPermission?, canMarkRead: Bool, canFlag: Bool, canMove: Bool, canDelete: Bool, canSend: Bool) {
        self.permission = permission
        self.canMarkRead = canMarkRead
        self.canFlag = canFlag
        self.canMove = canMove
        self.canDelete = canDelete
        self.canSend = canSend
    }

    /// `rights` is nil for a mailbox the cache does not know; the permission then decides alone, and without either
    /// the mailbox is treated as read only.
    public init(rights: MailboxRights?, permission: MailboxPermission?) {
        self.permission = permission
        let readOnly = permission == .readOnly
        let writable = permission.map { $0 > .readOnly } ?? false
        canMarkRead = !readOnly && (rights?.maySetSeen ?? writable)
        canFlag = !readOnly && (rights?.maySetKeywords ?? writable)
        canMove = !readOnly && (rights?.mayRemoveItems ?? writable)
        canDelete = canMove
        canSend = permission?.canSend ?? rights?.maySubmit ?? false
    }
}

/// The permission per Tarle Mail mailbox from `GET /api/v1/me`, shared with the outbox processor.
public final class PermissionBook: MailboxPermissionProvider {
    private let values = Mutex<[String: MailboxPermission]>([:])

    public init(_ permissions: [String: MailboxPermission] = [:]) {
        values.withLock { $0 = permissions }
    }

    public func update(_ permissions: [String: MailboxPermission]) {
        values.withLock { $0 = permissions }
    }

    /// Accepts any JMAP mailbox id and looks at the Tarle Mail mailbox it belongs to.
    public func permission(for mailboxId: String) -> MailboxPermission? {
        let owner = MailboxRef.owner(of: mailboxId)
        return values.withLock { $0[owner] }
    }

    public func permission(forMailbox mailboxId: String) async -> MailboxPermission? {
        permission(for: mailboxId)
    }
}
