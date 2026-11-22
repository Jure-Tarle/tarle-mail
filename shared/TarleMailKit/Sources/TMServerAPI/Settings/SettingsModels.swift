import Foundation

// Wire types of the B4 routes (docs/native-api-b4.md). Field names are the server's.

// MARK: Account settings

public struct UserProfile: Hashable, Codable, Sendable {
    public var id: String
    public var email: String
    public var name: String
    public var resetEmail: String?
    public var forwardingEmail: String?
    /// Setting a forwarding address needs a Pro or Team licence.
    public var canForwardEmail: Bool
    /// Absent in the answer to a profile update.
    public var hasAvatar: Bool?
}

/// Body of `PATCH /api/v1/settings/profile`.
public struct ProfileUpdate: Hashable, Encodable, Sendable {
    public var name: String
    /// An empty string clears it.
    public var resetEmail: String
    /// Nil keeps the stored address; an empty string clears it.
    public var forwardingEmail: String?

    public init(name: String, resetEmail: String, forwardingEmail: String? = nil) {
        self.name = name
        self.resetEmail = resetEmail
        self.forwardingEmail = forwardingEmail
    }
}

public struct ComposeSettings: Hashable, Codable, Sendable {
    public var trackOpensDefault: Bool
    /// 0, 5, 10, 15 or 30.
    public var undoSendSeconds: Int

    public init(trackOpensDefault: Bool, undoSendSeconds: Int) {
        self.trackOpensDefault = trackOpensDefault
        self.undoSendSeconds = undoSendSeconds
    }
}

/// Body of `PATCH /api/v1/settings/compose`; at least one field must be set.
public struct ComposeSettingsUpdate: Hashable, Encodable, Sendable {
    public var trackOpensDefault: Bool?
    public var undoSendSeconds: Int?

    public init(trackOpensDefault: Bool? = nil, undoSendSeconds: Int? = nil) {
        self.trackOpensDefault = trackOpensDefault
        self.undoSendSeconds = undoSendSeconds
    }
}

public enum RemoteContentMode: String, Hashable, Codable, Sendable {
    case ask
    case newSender = "new_sender"
    case allow
}

public struct RemoteContentSetting: Hashable, Decodable, Sendable {
    public var mode: RemoteContentMode
    /// Only with `sender` and mode `new_sender`.
    public var senderAllowed: Bool?
    /// Only when the senders were asked for.
    public var senders: [String]?
}

public struct DeviceKey: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var scopes: [String]
    public var createdAt: Date
    public var lastUsedAt: Date?
    public var pushEnabled: Bool
}

// MARK: Mailbox settings

/// A change of a nullable text field: leave it, set it, or clear it (JSON `null`).
public enum FieldUpdate<Value: Hashable & Sendable>: Hashable, Sendable {
    case unchanged
    case set(Value)
    case clear
}

/// The mailbox as `GET /api/v1/settings/mailboxes/{id}` returns it.
public struct MailboxSettings: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var userId: String
    public var domainId: String
    public var localPart: String
    public var hostname: String
    public var displayName: String?
    /// HTML as stored. Sanitise it before showing or sending it.
    public var signature: String?
    public var autoReplyEnabled: Bool
    public var autoReplySubject: String
    public var autoReplyBody: String
    public var useAllDomains: Bool?
    public var type: String
    public var disabled: Bool
    public var hasAvatar: Bool
    public var permission: String?
    public var canManageSharing: Bool
    public var isPrimary: Bool
    public var createdAt: Date?
}

/// Body of `PATCH /api/v1/settings/mailboxes/{id}`. Only these fields exist: the server answers 400 to anything else.
public struct MailboxSettingsUpdate: Hashable, Encodable, Sendable {
    public var displayName: FieldUpdate<String>
    public var signature: FieldUpdate<String>
    public var autoReplyEnabled: Bool?
    public var autoReplySubject: String?
    public var autoReplyBody: String?

    public init(
        displayName: FieldUpdate<String> = .unchanged, signature: FieldUpdate<String> = .unchanged,
        autoReplyEnabled: Bool? = nil, autoReplySubject: String? = nil, autoReplyBody: String? = nil
    ) {
        self.displayName = displayName
        self.signature = signature
        self.autoReplyEnabled = autoReplyEnabled
        self.autoReplySubject = autoReplySubject
        self.autoReplyBody = autoReplyBody
    }

    private enum Keys: String, CodingKey { case displayName, signature, autoReplyEnabled, autoReplySubject, autoReplyBody }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try Self.encode(displayName, forKey: .displayName, in: &container)
        try Self.encode(signature, forKey: .signature, in: &container)
        try container.encodeIfPresent(autoReplyEnabled, forKey: .autoReplyEnabled)
        try container.encodeIfPresent(autoReplySubject, forKey: .autoReplySubject)
        try container.encodeIfPresent(autoReplyBody, forKey: .autoReplyBody)
    }

    private static func encode(_ field: FieldUpdate<String>, forKey key: Keys, in container: inout KeyedEncodingContainer<Keys>) throws {
        switch field {
        case .unchanged: break
        case .set(let value): try container.encode(value, forKey: key)
        case .clear: try container.encodeNil(forKey: key)
        }
    }
}

/// The user's mailbox order and colours (`#rrggbb`).
public struct MailboxPreferences: Hashable, Codable, Sendable {
    public var mailboxIds: [String]
    public var colors: [String: String]
}

// MARK: Routing rules

/// A mailbox routing rule as listed. Domain rules are never returned.
public struct RoutingRule: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var mailboxId: String?
    public var matchField: String
    public var matchOperator: String
    public var matchValue: String
    /// `store`, `forward`, `spam` or `trash`.
    public var action: String
    public var folderId: String?
    public var forwardTo: String?
    public var keepCopy: Bool
    public var priority: Int
    public var createdAt: Date?
}

/// Body of `POST` and `PATCH /api/v1/settings/routing-rules`. A `PATCH` repeats the full rule with its `mailboxId`.
public struct RoutingRuleInput: Hashable, Encodable, Sendable {
    public enum MatchField: String, Hashable, Encodable, Sendable {
        case email
        case content
        case title
    }

    public enum MatchOperator: String, Hashable, Encodable, Sendable {
        case contains
        case exact
    }

    public enum Destination: Hashable, Sendable {
        case folder(id: String)
        /// The server refuses forwarding with ``MatchField/content`` (400).
        case forward(to: String, keepCopy: Bool)
        case spam
        case trash
    }

    public var mailboxId: String
    public var matchField: MatchField
    public var matchOperator: MatchOperator
    public var matchValue: String
    public var destination: Destination
    public var priority: Int

    public init(
        mailboxID: String, matchField: MatchField = .email, matchOperator: MatchOperator = .contains,
        matchValue: String, destination: Destination, priority: Int = 0
    ) {
        self.mailboxId = mailboxID
        self.matchField = matchField
        self.matchOperator = matchOperator
        self.matchValue = matchValue
        self.destination = destination
        self.priority = priority
    }

    private enum Keys: String, CodingKey {
        case mailboxId, matchField, matchOperator, matchValue, destination, forwardTo, keepCopy, priority
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(mailboxId, forKey: .mailboxId)
        try container.encode(matchField, forKey: .matchField)
        try container.encode(matchOperator, forKey: .matchOperator)
        try container.encode(matchValue, forKey: .matchValue)
        try container.encode(priority, forKey: .priority)
        switch destination {
        case .folder(let id): try container.encode("folder:\(id)", forKey: .destination)
        case .forward(let address, let keepCopy):
            try container.encode("forward", forKey: .destination)
            try container.encode(address, forKey: .forwardTo)
            try container.encode(keepCopy, forKey: .keepCopy)
        case .spam: try container.encode("spam", forKey: .destination)
        case .trash: try container.encode("trash", forKey: .destination)
        }
    }
}
