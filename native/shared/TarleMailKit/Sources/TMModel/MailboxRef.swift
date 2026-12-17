/// System folders of a Tarle Mail mailbox. Raw values are the server's JMAP roles.
public enum SystemRole: String, CaseIterable, Hashable, Codable, Sendable {
    case inbox, sent, drafts, archive, junk, trash
}

/// Structured form of a JMAP Mailbox id. The string form mirrors
/// `src/lib/jmap/ids.ts` of the web server: `<mb>`, `<mb>~<role>`, `<mb>~f~<folderId>`.
public enum MailboxRef: Hashable, Sendable {
    /// Top-level mailbox holding all of its mail.
    case account(mailboxId: String)
    case role(mailboxId: String, role: SystemRole)
    case folder(mailboxId: String, folderId: String)

    static let separator: Character = "~"

    public var encoded: String {
        switch self {
        case .account(let mailboxId):
            mailboxId
        case .role(let mailboxId, let role):
            "\(mailboxId)~\(role.rawValue)"
        case .folder(let mailboxId, let folderId):
            "\(mailboxId)~f~\(folderId)"
        }
    }

    /// Returns nil for any id the server would not produce. Unlike the server,
    /// an empty mailbox id (`~inbox`) is rejected as well.
    public init?(encoded: String) {
        let parts = encoded.split(separator: Self.separator, omittingEmptySubsequences: false).map(String.init)
        guard let mailboxId = parts.first, !mailboxId.isEmpty else { return nil }
        switch parts.count {
        case 1:
            self = .account(mailboxId: mailboxId)
        case 2:
            guard let role = SystemRole(rawValue: parts[1]) else { return nil }
            self = .role(mailboxId: mailboxId, role: role)
        case 3:
            guard parts[1] == "f", !parts[2].isEmpty else { return nil }
            self = .folder(mailboxId: mailboxId, folderId: parts[2])
        default:
            return nil
        }
    }
}

extension MailboxRef: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let string = try container.decode(String.self)
        guard let ref = MailboxRef(encoded: string) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Malformed mailbox id: \(string)")
        }
        self = ref
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(encoded)
    }
}
