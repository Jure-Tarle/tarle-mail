import Foundation
import TMModel

public struct JMAPBodyPart: Decodable, Equatable, Sendable {
    public var partId: String?
    public var blobId: BlobRef?
    public var size: Int?
    public var name: String?
    public var type: String?
    public var charset: String?
    public var disposition: String?
    public var cid: String?
    public var subParts: [JMAPBodyPart]?
}

public struct JMAPBodyValue: Decodable, Equatable, Sendable {
    public var value: String
    public var isEncodingProblem: Bool?
    public var isTruncated: Bool?
}

/// The Email object as `Email/get` returns it. Every property is optional because the call asks for a subset
/// (``EmailProperties``); `summary()` and `detail()` check what the TMModel types need.
public struct JMAPEmail: Decodable, Equatable, Sendable {
    public var id: String?
    public var blobId: BlobRef?
    public var threadId: String?
    public var mailboxIds: [String: Bool]?
    public var keywords: [String: Bool]?
    public var size: Int?
    public var receivedAt: Date?
    public var sentAt: Date?
    public var messageId: [String]?
    public var inReplyTo: [String]?
    public var references: [String]?
    public var from: [EmailAddress]?
    public var to: [EmailAddress]?
    public var cc: [EmailAddress]?
    public var bcc: [EmailAddress]?
    public var replyTo: [EmailAddress]?
    public var subject: String?
    public var hasAttachment: Bool?
    public var preview: String?
    public var bodyStructure: JMAPBodyPart?
    public var bodyValues: [String: JMAPBodyValue]?
    public var textBody: [JMAPBodyPart]?
    public var htmlBody: [JMAPBodyPart]?
    public var attachments: [JMAPBodyPart]?
    /// `header:Name[:form]` properties by their full property name.
    public var headerProperties: [String: JSONValue]

    private enum CodingKeys: String, CodingKey {
        case id, blobId, threadId, mailboxIds, keywords, size, receivedAt, sentAt, messageId, inReplyTo, references
        case from, to, cc, bcc, replyTo, subject, hasAttachment, preview, bodyStructure, bodyValues
        case textBody, htmlBody, attachments
    }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        blobId = try c.decodeIfPresent(BlobRef.self, forKey: .blobId)
        threadId = try c.decodeIfPresent(String.self, forKey: .threadId)
        mailboxIds = try c.decodeIfPresent([String: Bool].self, forKey: .mailboxIds)
        keywords = try c.decodeIfPresent([String: Bool].self, forKey: .keywords)
        size = try c.decodeIfPresent(Int.self, forKey: .size)
        receivedAt = try c.decodeIfPresent(Date.self, forKey: .receivedAt)
        sentAt = try c.decodeIfPresent(Date.self, forKey: .sentAt)
        messageId = try c.decodeIfPresent([String].self, forKey: .messageId)
        inReplyTo = try c.decodeIfPresent([String].self, forKey: .inReplyTo)
        references = try c.decodeIfPresent([String].self, forKey: .references)
        from = try c.decodeIfPresent([EmailAddress].self, forKey: .from)
        to = try c.decodeIfPresent([EmailAddress].self, forKey: .to)
        cc = try c.decodeIfPresent([EmailAddress].self, forKey: .cc)
        bcc = try c.decodeIfPresent([EmailAddress].self, forKey: .bcc)
        replyTo = try c.decodeIfPresent([EmailAddress].self, forKey: .replyTo)
        subject = try c.decodeIfPresent(String.self, forKey: .subject)
        hasAttachment = try c.decodeIfPresent(Bool.self, forKey: .hasAttachment)
        preview = try c.decodeIfPresent(String.self, forKey: .preview)
        bodyStructure = try c.decodeIfPresent(JMAPBodyPart.self, forKey: .bodyStructure)
        bodyValues = try c.decodeIfPresent([String: JMAPBodyValue].self, forKey: .bodyValues)
        textBody = try c.decodeIfPresent([JMAPBodyPart].self, forKey: .textBody)
        htmlBody = try c.decodeIfPresent([JMAPBodyPart].self, forKey: .htmlBody)
        attachments = try c.decodeIfPresent([JMAPBodyPart].self, forKey: .attachments)

        let dynamic = try decoder.container(keyedBy: AnyKey.self)
        var headers: [String: JSONValue] = [:]
        for key in dynamic.allKeys where key.stringValue.hasPrefix("header:") {
            headers[key.stringValue] = try dynamic.decode(JSONValue.self, forKey: key)
        }
        headerProperties = headers
    }
}

/// `properties` lists for `Email/get`. The server only answers properties that are listed, `id` excepted.
public enum EmailProperties {
    /// What ``JMAPEmail/summary()`` needs.
    public static let summary = [
        "id", "threadId", "mailboxIds", "keywords", "from", "to", "subject", "receivedAt", "sentAt", "preview",
        "hasAttachment", "size",
    ]

    /// What ``JMAPEmail/detail()`` needs; fetch with `fetchTextBodyValues` and `fetchHTMLBodyValues`.
    public static let detail =
        summary + [
            "cc", "bcc", "replyTo", "messageId", "inReplyTo", "references", "textBody", "htmlBody", "attachments",
            "bodyValues",
        ]
}

// MARK: Mapping to TMModel

extension JMAPEmail {
    public func summary() throws -> EmailSummary {
        let id = try required(id, "id")
        let mailboxIds = try required(mailboxIds, "mailboxIds")
        return EmailSummary(
            id: id,
            threadId: try required(threadId, "threadId"),
            mailboxIds: try Set(
                mailboxIds.filter { $0.value }.map { entry in
                    guard let ref = MailboxRef(encoded: entry.key) else {
                        throw JMAPError.malformedResponse("Email \(id) has malformed mailbox id \(entry.key)")
                    }
                    return ref.encoded
                }
            ),
            keywords: Set((keywords ?? [:]).filter { $0.value }.map { Keyword(rawValue: $0.key) }),
            from: from ?? [],
            to: to ?? [],
            subject: subject,
            receivedAt: try required(receivedAt, "receivedAt"),
            sentAt: sentAt,
            preview: preview ?? "",
            hasAttachment: hasAttachment ?? false,
            size: size ?? 0
        )
    }

    /// Needs `bodyValues` for the text bodies; without them the bodies are nil.
    public func detail() throws -> EmailDetail {
        EmailDetail(
            summary: try summary(),
            cc: cc ?? [],
            bcc: bcc ?? [],
            replyTo: replyTo ?? [],
            messageId: messageId ?? [],
            inReplyTo: inReplyTo ?? [],
            references: references ?? [],
            headers: headerProperties.sorted { $0.key < $1.key }.compactMap { key, value in
                // Only raw and text forms are strings; address and id lists have no EmailHeader form.
                guard let text = value.stringValue else { return nil }
                let pieces = key.split(separator: ":")
                guard pieces.count >= 2 else { return nil }
                return EmailHeader(name: String(pieces[1]), value: text.trimmingCharacters(in: .whitespaces))
            },
            textBody: bodyText(of: textBody, type: "text/plain"),
            htmlBody: bodyText(of: htmlBody, type: "text/html"),
            attachments: (attachments ?? []).compactMap { part in
                // A part without a blob id cannot be downloaded.
                guard let blobId = part.blobId else { return nil }
                return Attachment(
                    blobId: blobId, name: part.name, type: part.type ?? "application/octet-stream",
                    size: part.size ?? 0, cid: part.cid, isInline: part.disposition == "inline"
                )
            }
        )
    }

    private func required<T>(_ value: T?, _ property: String) throws -> T {
        guard let value else { throw JMAPError.malformedResponse("Email is missing \(property)") }
        return value
    }

    /// The server lists the HTML part in `textBody` when a message has no plain text, so parts are picked by type.
    private func bodyText(of parts: [JMAPBodyPart]?, type: String) -> String? {
        let values = (parts ?? []).filter { $0.type == type }.compactMap { part in
            part.partId.flatMap { bodyValues?[$0]?.value }
        }
        return values.isEmpty ? nil : values.joined()
    }
}
