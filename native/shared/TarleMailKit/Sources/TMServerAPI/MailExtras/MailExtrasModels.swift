import Foundation

// Wire types of the B3 routes (docs/native-api-b3a.md, docs/native-api-b3b.md). Field names are the server's.

// MARK: Lists and counts

public enum MessageListView: String, Sendable {
    case snoozed
    case scheduled
}

public enum ReadFilter: String, Sendable {
    case read
    case unread
}

/// Query of the list routes. The server caps `limit` at 100 (default 50).
public struct MessageListQuery: Hashable, Sendable {
    public var mailboxID: String?
    public var limit: Int?
    public var offset: Int?
    public var groupByThread: Bool
    public var search: String?
    public var read: ReadFilter?
    public var starredOnly: Bool

    public init(
        mailboxID: String? = nil, limit: Int? = nil, offset: Int? = nil, groupByThread: Bool = false,
        search: String? = nil, read: ReadFilter? = nil, starredOnly: Bool = false
    ) {
        self.mailboxID = mailboxID
        self.limit = limit
        self.offset = offset
        self.groupByThread = groupByThread
        self.search = search
        self.read = read
        self.starredOnly = starredOnly
    }

    var queryItems: [URLQueryItem] {
        var items: [URLQueryItem] = []
        if let mailboxID { items.append(URLQueryItem(name: "mailboxId", value: mailboxID)) }
        if let limit { items.append(URLQueryItem(name: "limit", value: String(limit))) }
        if let offset { items.append(URLQueryItem(name: "offset", value: String(offset))) }
        if groupByThread { items.append(URLQueryItem(name: "group", value: "thread")) }
        if let search { items.append(URLQueryItem(name: "q", value: search)) }
        if let read { items.append(URLQueryItem(name: "read", value: read.rawValue)) }
        if starredOnly { items.append(URLQueryItem(name: "starred", value: "true")) }
        return items
    }
}

/// One row of the message list: no bodies, `snippet` instead.
public struct ListedMessage: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var userId: String
    public var mailboxId: String?
    public var folderId: String?
    public var direction: String
    public var fromAddr: String
    /// Comma-separated; may include display names.
    public var toAddr: String
    public var ccAddr: String?
    public var subject: String?
    public var snippet: String?
    public var status: String
    public var read: Bool
    public var starred: Bool
    public var snoozedUntil: Date?
    public var hasUnsubscribe: Bool?
    /// Set on rows of the scheduled list.
    public var scheduledAt: Date?
    public var openCount: Int?
    public var noteCount: Int?
    public var threadId: String?
    public var threadCount: Int?
    public var threadUnread: Int?
    public var threadMessageIds: [String]?
    public var createdAt: Date
}

public struct MessageListPage: Hashable, Codable, Sendable {
    public var messages: [ListedMessage]
    public var total: Int
    public var limit: Int
    public var offset: Int
    public var grouped: Bool?
}

public struct FolderCount: Hashable, Codable, Sendable {
    public var total: Int
    public var unread: Int
}

public struct MailboxCount: Hashable, Codable, Sendable {
    public var mailboxId: String
    public var total: Int
    public var unread: Int
    public var inbox: Int
    public var inboxUnread: Int
}

public struct MessageCounts: Hashable, Codable, Sendable {
    public struct Folders: Hashable, Codable, Sendable {
        public var inbox: FolderCount
        public var starred: FolderCount
        public var snoozed: FolderCount
        public var sent: FolderCount
        public var scheduled: FolderCount
        public var drafts: FolderCount
        public var archived: FolderCount
        public var spam: FolderCount
        public var trash: FolderCount
    }

    public var folders: Folders
    public var customFolders: [String: FolderCount]
    public var mailboxes: [MailboxCount]
}

// MARK: Scheduled send

/// Body of `POST /api/v1/send` with `scheduledAt` (`sendEmailSchema`). A key with only `mail:extras` may only schedule.
public struct ScheduledSend: Hashable, Encodable, Sendable {
    public struct Attachment: Hashable, Encodable, Sendable {
        public var filename: String
        public var type: String
        public var contentBase64: String

        public init(filename: String, type: String = "application/octet-stream", contentBase64: String) {
            self.filename = filename
            self.type = type
            self.contentBase64 = contentBase64
        }
    }

    public var from: String
    public var to: [String]
    public var cc: [String]?
    public var bcc: [String]?
    public var subject: String
    public var text: String?
    public var html: String?
    public var mailboxId: String
    public var inReplyTo: String?
    public var references: String?
    public var threadId: String?
    public var attachments: [Attachment]?
    public var scheduledAt: Date
    public var undoSend: Bool?
    public var trackOpens: Bool?
    public var followUpDays: Int?

    public init(
        from: String, to: [String], cc: [String]? = nil, bcc: [String]? = nil, subject: String, text: String? = nil,
        html: String? = nil, mailboxID: String, inReplyTo: String? = nil, references: String? = nil,
        threadID: String? = nil, attachments: [Attachment]? = nil, scheduledAt: Date, undoSend: Bool? = nil,
        trackOpens: Bool? = nil, followUpDays: Int? = nil
    ) {
        self.from = from
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.text = text
        self.html = html
        self.mailboxId = mailboxID
        self.inReplyTo = inReplyTo
        self.references = references
        self.threadId = threadID
        self.attachments = attachments
        self.scheduledAt = scheduledAt
        self.undoSend = undoSend
        self.trackOpens = trackOpens
        self.followUpDays = followUpDays
    }
}

public struct ScheduledSendResult: Hashable, Codable, Sendable {
    public var messageId: String
    public var scheduled: Bool
    public var scheduledAt: Date?
}

// MARK: Follow-ups

public struct DueFollowUp: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var messageId: String
    public var mailboxId: String?
    public var subject: String?
    public var toAddr: String
    public var sentAt: Date
    public var dueAt: Date
}

public struct FollowUp: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var status: String
    public var dueAt: Date
}

// MARK: Templates

public struct MessageTemplate: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    /// The template's title.
    public var subject: String?
    public var htmlBody: String?
    public var textBody: String?
}

/// Body of `POST /api/v1/templates`. `title` is trimmed to 200 characters by the server; `html` or `text` must have content.
public struct NewTemplate: Hashable, Encodable, Sendable {
    public var mailboxId: String
    public var from: String
    public var title: String
    public var html: String?
    public var text: String?

    public init(mailboxID: String, from: String, title: String, html: String? = nil, text: String? = nil) {
        self.mailboxId = mailboxID
        self.from = from
        self.title = title
        self.html = html
        self.text = text
    }
}

/// Body of `PATCH /api/v1/templates/{id}`: omitted fields keep their value.
public struct TemplateUpdate: Hashable, Encodable, Sendable {
    public var title: String?
    public var html: String?
    public var text: String?

    public init(title: String? = nil, html: String? = nil, text: String? = nil) {
        self.title = title
        self.html = html
        self.text = text
    }
}

// MARK: Notes

public struct ConversationNote: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var html: String
    /// The email the note is about; nil when it is about the whole conversation.
    public var messageId: String?
    public var authorName: String?
    public var authorId: String?
    public var authorHasAvatar: Bool
    public var createdAt: Date
    public var updatedAt: Date
    public var canEdit: Bool
    public var canDelete: Bool
}

// MARK: Unsubscribe

public enum UnsubscribeAction: String, Hashable, Encodable, Sendable {
    case unsubscribe
    case unsubscribeAndTrash = "unsubscribe_and_trash"
}

/// Answer of `POST /api/v1/messages/{id}/unsubscribe`.
public struct UnsubscribeResult: Hashable, Decodable, Sendable {
    public enum Method: String, Hashable, Decodable, Sendable {
        case oneClick = "one-click"
        case mailto
        case link
    }

    public struct Preview: Hashable, Decodable, Sendable {
        public var sender: String
        public var count: Int
    }

    public var ok: Bool
    public var method: Method?
    /// For ``Method/link``: the app opens it so the person can finish.
    public var url: URL?
    public var trashedCount: Int?
    /// Only with `previewOnly`.
    public var preview: Preview?
}

// MARK: Sender details

public struct AuthenticationMethod: Hashable, Codable, Sendable {
    /// Provider verdict such as `PASS`, `FAIL` or `SOFTFAIL`.
    public var status: String
    public var detail: String?
}

public struct MessageAuthentication: Hashable, Codable, Sendable {
    public var spf: AuthenticationMethod?
    public var dkim: AuthenticationMethod?
    public var dmarc: AuthenticationMethod?
    public var signedBy: String?
    public var mailedBy: String?
    public var senderIp: String?
    public var encryption: String?
    public var aligned: Bool?
}

/// `{ available: true, ... }` or `{ available: false, reason }`.
public enum MessageAuthenticationResult: Hashable, Decodable, Sendable {
    case available(MessageAuthentication)
    /// `reason` is `outbound`, `not-retained`, `unavailable` or `untrusted`.
    case unavailable(reason: String)

    private enum Keys: String, CodingKey { case available, reason }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        if try container.decode(Bool.self, forKey: .available) {
            self = .available(try MessageAuthentication(from: decoder))
        } else {
            self = .unavailable(reason: try container.decode(String.self, forKey: .reason))
        }
    }
}

// MARK: Open tracking

public struct MessageOpenEvent: Hashable, Codable, Sendable {
    public var openedAt: Date
    public var client: String?
    public var device: String?
    public var country: String?
    public var city: String?
    /// A privacy proxy or security scanner, not a person reading.
    public var automated: Bool
}

public struct MessageTrackingSummary: Hashable, Codable, Sendable {
    public var openCount: Int
    public var firstOpenedAt: Date?
    public var lastOpenedAt: Date?
    public var onlyAutomated: Bool
    public var opens: [MessageOpenEvent]
}

// MARK: Save to Drive

/// The Drive item the server created (or found) for a saved attachment.
public struct SavedDriveItem: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var kind: String
    public var name: String
    public var size: Int64?
    public var contentType: String?
    public var parentId: String?
    public var ownerId: String
    public var role: String
    public var trashedAt: Date?
    public var updatedAt: Date
}

public struct SaveToDriveResult: Hashable, Decodable, Sendable {
    public var item: SavedDriveItem
    public var alreadySaved: Bool

    private enum Keys: String, CodingKey { case item, alreadySaved }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        item = try container.decode(SavedDriveItem.self, forKey: .item)
        alreadySaved = try container.decodeIfPresent(Bool.self, forKey: .alreadySaved) ?? false
    }
}
