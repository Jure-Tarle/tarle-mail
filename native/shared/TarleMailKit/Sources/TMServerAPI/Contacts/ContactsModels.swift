import Foundation

// Wire types of the B5 routes (docs/native-api-b5.md). Field names are the server's.

/// A contact of the mailbox owner. The listing, search and `contact(mailboxID:address:)` send every field;
/// the empty card of an unknown address and the answers of block and unblock carry only some, so the rest
/// has its neutral value.
public struct Contact: Hashable, Codable, Sendable, Identifiable {
    public enum Source: String, Hashable, Codable, Sendable {
        case manual
        case inbound
        case outbound
    }

    /// Nil for the empty card of an address that is not stored.
    public var id: String?
    public var userId: String?
    public var email: String
    public var displayName: String?
    /// Nil for the empty card of an unknown address.
    public var source: Source?
    public var blocked: Bool
    public var remoteContentAllowed: Bool
    public var lastSeenAt: Date?
    public var createdAt: Date?
    public var hasAvatar: Bool

    public init(
        id: String? = nil, userId: String? = nil, email: String, displayName: String? = nil, source: Source? = nil,
        blocked: Bool = false, remoteContentAllowed: Bool = false, lastSeenAt: Date? = nil, createdAt: Date? = nil,
        hasAvatar: Bool = false
    ) {
        self.id = id
        self.userId = userId
        self.email = email
        self.displayName = displayName
        self.source = source
        self.blocked = blocked
        self.remoteContentAllowed = remoteContentAllowed
        self.lastSeenAt = lastSeenAt
        self.createdAt = createdAt
        self.hasAvatar = hasAvatar
    }

    private enum Keys: String, CodingKey {
        case id, userId, email, displayName, source, blocked, remoteContentAllowed, lastSeenAt, createdAt, hasAvatar
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        userId = try container.decodeIfPresent(String.self, forKey: .userId)
        email = try container.decode(String.self, forKey: .email)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
        source = try? container.decodeIfPresent(Source.self, forKey: .source)
        blocked = try container.decodeIfPresent(Bool.self, forKey: .blocked) ?? false
        remoteContentAllowed = try container.decodeIfPresent(Bool.self, forKey: .remoteContentAllowed) ?? false
        lastSeenAt = try container.decodeIfPresent(Date.self, forKey: .lastSeenAt)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
        hasAvatar = try container.decodeIfPresent(Bool.self, forKey: .hasAvatar) ?? false
    }
}
