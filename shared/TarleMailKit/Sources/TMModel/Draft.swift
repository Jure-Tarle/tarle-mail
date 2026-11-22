import Foundation

/// A message being composed. `messageId` is created with the draft and stays the same
/// across retries so a send can be recognised on the server (plans/03 section 5, rule 3).
public struct Draft: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    /// Server email id once the draft has been saved remotely.
    public var emailId: String?
    public var identityId: IdentityID?
    public var to: [EmailAddress]
    public var cc: [EmailAddress]
    public var bcc: [EmailAddress]
    public var subject: String
    public var textBody: String
    public var htmlBody: String?
    public var inReplyTo: [String]
    public var references: [String]
    public var attachments: [Attachment]
    public var messageId: String
    public var updatedAt: Date

    public init(
        id: UUID = UUID(), emailId: String? = nil, identityId: IdentityID? = nil, to: [EmailAddress] = [],
        cc: [EmailAddress] = [], bcc: [EmailAddress] = [], subject: String = "", textBody: String = "",
        htmlBody: String? = nil, inReplyTo: [String] = [], references: [String] = [], attachments: [Attachment] = [],
        messageId: String, updatedAt: Date
    ) {
        self.id = id
        self.emailId = emailId
        self.identityId = identityId
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.textBody = textBody
        self.htmlBody = htmlBody
        self.inReplyTo = inReplyTo
        self.references = references
        self.attachments = attachments
        self.messageId = messageId
        self.updatedAt = updatedAt
    }
}
