import Foundation

public struct EmailAddress: Hashable, Codable, Sendable {
    public var name: String?
    public var email: String

    public init(name: String? = nil, email: String) {
        self.name = name
        self.email = email
    }
}

/// JMAP keyword, for example `$seen`. Unknown keywords round-trip unchanged.
public struct Keyword: RawRepresentable, Hashable, Codable, Sendable {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let seen = Keyword(rawValue: "$seen")
    public static let flagged = Keyword(rawValue: "$flagged")
    public static let draft = Keyword(rawValue: "$draft")
    public static let answered = Keyword(rawValue: "$answered")
    public static let forwarded = Keyword(rawValue: "$forwarded")
    public static let junk = Keyword(rawValue: "$junk")
    public static let notJunk = Keyword(rawValue: "$notjunk")
}

public struct Attachment: Hashable, Codable, Sendable {
    public var blobId: BlobRef
    public var name: String?
    public var type: String
    public var size: Int
    /// Content-ID for inline parts referenced as `cid:` from the HTML body.
    public var cid: String?
    public var isInline: Bool

    public init(blobId: BlobRef, name: String? = nil, type: String, size: Int, cid: String? = nil, isInline: Bool = false) {
        self.blobId = blobId
        self.name = name
        self.type = type
        self.size = size
        self.cid = cid
        self.isInline = isInline
    }
}

public struct EmailSummary: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var threadId: String
    /// JMAP Mailbox ids, see ``MailboxRef``.
    public var mailboxIds: Set<String>
    public var keywords: Set<Keyword>
    public var from: [EmailAddress]
    public var to: [EmailAddress]
    public var subject: String?
    public var receivedAt: Date
    public var sentAt: Date?
    public var preview: String
    public var hasAttachment: Bool
    public var size: Int

    public init(
        id: String, threadId: String, mailboxIds: Set<String>, keywords: Set<Keyword> = [], from: [EmailAddress] = [],
        to: [EmailAddress] = [], subject: String? = nil, receivedAt: Date, sentAt: Date? = nil, preview: String = "",
        hasAttachment: Bool = false, size: Int = 0
    ) {
        self.id = id
        self.threadId = threadId
        self.mailboxIds = mailboxIds
        self.keywords = keywords
        self.from = from
        self.to = to
        self.subject = subject
        self.receivedAt = receivedAt
        self.sentAt = sentAt
        self.preview = preview
        self.hasAttachment = hasAttachment
        self.size = size
    }

    /// No `$seen` keyword.
    public var isUnread: Bool { !keywords.contains(.seen) }
    public var isFlagged: Bool { keywords.contains(.flagged) }
}

public struct EmailHeader: Hashable, Codable, Sendable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

public struct EmailDetail: Hashable, Codable, Sendable, Identifiable {
    public var summary: EmailSummary
    public var cc: [EmailAddress]
    public var bcc: [EmailAddress]
    public var replyTo: [EmailAddress]
    /// `Message-ID`, `In-Reply-To` and `References` values without angle brackets.
    public var messageId: [String]
    public var inReplyTo: [String]
    public var references: [String]
    public var headers: [EmailHeader]
    public var textBody: String?
    public var htmlBody: String?
    public var attachments: [Attachment]

    public var id: String { summary.id }

    public init(
        summary: EmailSummary, cc: [EmailAddress] = [], bcc: [EmailAddress] = [], replyTo: [EmailAddress] = [],
        messageId: [String] = [], inReplyTo: [String] = [], references: [String] = [], headers: [EmailHeader] = [],
        textBody: String? = nil, htmlBody: String? = nil, attachments: [Attachment] = []
    ) {
        self.summary = summary
        self.cc = cc
        self.bcc = bcc
        self.replyTo = replyTo
        self.messageId = messageId
        self.inReplyTo = inReplyTo
        self.references = references
        self.headers = headers
        self.textBody = textBody
        self.htmlBody = htmlBody
        self.attachments = attachments
    }
}

public struct ThreadSummary: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    /// Email ids of the thread in delivery order.
    public var emailIds: [String]
    public var subject: String?
    public var participants: [EmailAddress]
    public var latestReceivedAt: Date
    public var unreadCount: Int
    public var hasAttachment: Bool

    public init(
        id: String, emailIds: [String], subject: String? = nil, participants: [EmailAddress] = [],
        latestReceivedAt: Date, unreadCount: Int = 0, hasAttachment: Bool = false
    ) {
        self.id = id
        self.emailIds = emailIds
        self.subject = subject
        self.participants = participants
        self.latestReceivedAt = latestReceivedAt
        self.unreadCount = unreadCount
        self.hasAttachment = hasAttachment
    }
}
