import Foundation
import TMModel

// MARK: Email/get

/// The server needs an explicit id list (or a reference); `ids: null` is `requestTooLarge`.
public struct EmailGet: JMAPMethod {
    public typealias Response = JMAPGetResponse<JMAPEmail>
    public static let name = "Email/get"
    public static let capabilities = [JMAPCapability.mail]
    public static let isReadOnly = true

    public var ids: JMAPIDs
    /// Nil asks for every property. See ``EmailProperties``.
    public var properties: [String]?
    public var fetchTextBodyValues: Bool
    public var fetchHTMLBodyValues: Bool
    public var maxBodyValueBytes: Int?

    public init(
        ids: JMAPIDs, properties: [String]? = EmailProperties.summary, fetchTextBodyValues: Bool = false,
        fetchHTMLBodyValues: Bool = false, maxBodyValueBytes: Int? = nil
    ) {
        self.ids = ids
        self.properties = properties
        self.fetchTextBodyValues = fetchTextBodyValues
        self.fetchHTMLBodyValues = fetchHTMLBodyValues
        self.maxBodyValueBytes = maxBodyValueBytes
    }

    public func arguments() -> [String: JSONValue] {
        var arguments: [String: JSONValue] = [:]
        ids.put(into: &arguments)
        if let properties { arguments["properties"] = .strings(properties) }
        if fetchTextBodyValues { arguments["fetchTextBodyValues"] = true }
        if fetchHTMLBodyValues { arguments["fetchHTMLBodyValues"] = true }
        if let maxBodyValueBytes { arguments["maxBodyValueBytes"] = .int(maxBodyValueBytes) }
        return arguments
    }

    public func split(limits: JMAPLimits) -> [EmailGet] {
        ids.chunked(limit: limits.maxObjectsInGet).map {
            EmailGet(
                ids: $0, properties: properties, fetchTextBodyValues: fetchTextBodyValues,
                fetchHTMLBodyValues: fetchHTMLBodyValues, maxBodyValueBytes: maxBodyValueBytes
            )
        }
    }

    public static func merge(_ parts: [Response]) -> Response { Response.merge(parts) }
}

// MARK: Email/query

public struct EmailQuery: JMAPMethod {
    public typealias Response = JMAPQueryResponse
    public static let name = "Email/query"
    public static let capabilities = [JMAPCapability.mail]
    public static let isReadOnly = true

    public var filter: EmailFilter?
    public var sort: [JMAPComparator]
    public var position: Int?
    public var anchor: String?
    public var anchorOffset: Int?
    /// Above `maxQueryLimit` the query is paged with several calls (not with an anchor or a negative position).
    public var limit: Int?
    public var calculateTotal: Bool
    public var collapseThreads: Bool

    public init(
        filter: EmailFilter? = nil, sort: [JMAPComparator] = [], position: Int? = nil, anchor: String? = nil,
        anchorOffset: Int? = nil, limit: Int? = nil, calculateTotal: Bool = false, collapseThreads: Bool = false
    ) {
        self.filter = filter
        self.sort = sort
        self.position = position
        self.anchor = anchor
        self.anchorOffset = anchorOffset
        self.limit = limit
        self.calculateTotal = calculateTotal
        self.collapseThreads = collapseThreads
    }

    public func arguments() -> [String: JSONValue] {
        var arguments: [String: JSONValue] = [:]
        if let filter { arguments["filter"] = filter.json }
        if !sort.isEmpty { arguments["sort"] = .array(sort.map(\.json)) }
        if let position { arguments["position"] = .int(position) }
        if let anchor { arguments["anchor"] = .string(anchor) }
        if let anchorOffset { arguments["anchorOffset"] = .int(anchorOffset) }
        if let limit { arguments["limit"] = .int(limit) }
        if calculateTotal { arguments["calculateTotal"] = true }
        if collapseThreads { arguments["collapseThreads"] = true }
        return arguments
    }

    public func split(limits: JMAPLimits) -> [EmailQuery] {
        guard let limit, limit > limits.maxQueryLimit, anchor == nil, (position ?? 0) >= 0 else { return [self] }
        return stride(from: 0, to: limit, by: limits.maxQueryLimit).enumerated().map { index, offset in
            var part = self
            part.position = (position ?? 0) + offset
            part.limit = min(limits.maxQueryLimit, limit - offset)
            part.calculateTotal = calculateTotal && index == 0
            return part
        }
    }

    public static func merge(_ parts: [Response]) -> Response { Response.merge(parts) }
}

/// The server always answers `cannotCalculateChanges`; the call exists so the client handles it as a defined error.
public struct EmailQueryChanges: JMAPMethod {
    public typealias Response = JMAPQueryChangesResponse
    public static let name = "Email/queryChanges"
    public static let capabilities = [JMAPCapability.mail]
    public static let isReadOnly = true

    public var filter: EmailFilter?
    public var sort: [JMAPComparator]
    public var sinceQueryState: String

    public init(sinceQueryState: String, filter: EmailFilter? = nil, sort: [JMAPComparator] = []) {
        self.sinceQueryState = sinceQueryState
        self.filter = filter
        self.sort = sort
    }

    public func arguments() -> [String: JSONValue] {
        var arguments: [String: JSONValue] = ["sinceQueryState": .string(sinceQueryState)]
        if let filter { arguments["filter"] = filter.json }
        if !sort.isEmpty { arguments["sort"] = .array(sort.map(\.json)) }
        return arguments
    }
}

public struct EmailChanges: JMAPMethod {
    public typealias Response = JMAPChangesResponse
    public static let name = "Email/changes"
    public static let capabilities = [JMAPCapability.mail]
    public static let isReadOnly = true

    public var sinceState: String
    public var maxChanges: Int?

    public init(sinceState: String, maxChanges: Int? = nil) {
        self.sinceState = sinceState
        self.maxChanges = maxChanges
    }

    public func arguments() -> [String: JSONValue] {
        var arguments: [String: JSONValue] = ["sinceState": .string(sinceState)]
        if let maxChanges { arguments["maxChanges"] = .int(maxChanges) }
        return arguments
    }
}

// MARK: Email/set

/// A draft for `Email/set` create. The server accepts drafts only, in a Drafts mailbox.
public struct EmailDraft: Equatable, Sendable {
    public struct Attachment: Equatable, Sendable {
        public var blobId: BlobRef
        public var name: String
        public var type: String
        public var cid: String?
        public var isInline: Bool

        public init(blobId: BlobRef, name: String, type: String, cid: String? = nil, isInline: Bool = false) {
            self.blobId = blobId
            self.name = name
            self.type = type
            self.cid = cid
            self.isInline = isInline
        }
    }

    /// A `MailboxRef.role(_, .drafts)` mailbox.
    public var mailbox: MailboxRef
    public var from: EmailAddress
    public var to: [EmailAddress]
    public var cc: [EmailAddress]
    public var bcc: [EmailAddress]
    public var subject: String
    public var textBody: String?
    public var htmlBody: String?
    public var inReplyTo: [String]
    public var references: [String]
    /// The Message-ID the server keeps on the message, without angle brackets (RFC 8621 `messageId` is a list of
    /// ids). The client finds its draft or sent copy again with the `Message-ID` header filter after a lost response.
    public var messageId: String?
    public var attachments: [Attachment]

    public init(
        mailbox: MailboxRef, from: EmailAddress, to: [EmailAddress] = [], cc: [EmailAddress] = [],
        bcc: [EmailAddress] = [], subject: String = "", textBody: String? = nil, htmlBody: String? = nil,
        inReplyTo: [String] = [], references: [String] = [], messageId: String? = nil, attachments: [Attachment] = []
    ) {
        self.mailbox = mailbox
        self.from = from
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.textBody = textBody
        self.htmlBody = htmlBody
        self.inReplyTo = inReplyTo
        self.references = references
        self.messageId = messageId
        self.attachments = attachments
    }

    private static func addresses(_ list: [EmailAddress]) -> JSONValue {
        .array(list.map { .compact(["name": $0.name.map { .string($0) }, "email": .string($0.email)]) })
    }

    var json: JSONValue {
        var object: [String: JSONValue] = [
            "mailboxIds": [mailbox.encoded: true], "keywords": ["$draft": true],
            "from": Self.addresses([from]), "subject": .string(subject),
        ]
        if !to.isEmpty { object["to"] = Self.addresses(to) }
        if !cc.isEmpty { object["cc"] = Self.addresses(cc) }
        if !bcc.isEmpty { object["bcc"] = Self.addresses(bcc) }
        if !inReplyTo.isEmpty { object["inReplyTo"] = .strings(inReplyTo) }
        if !references.isEmpty { object["references"] = .strings(references) }
        if let messageId { object["messageId"] = .strings([messageId]) }
        var bodyValues: [String: JSONValue] = [:]
        if let textBody {
            bodyValues["1"] = ["value": .string(textBody)]
            object["textBody"] = [["partId": "1", "type": "text/plain"]]
        }
        if let htmlBody {
            bodyValues["2"] = ["value": .string(htmlBody)]
            object["htmlBody"] = [["partId": "2", "type": "text/html"]]
        }
        if !bodyValues.isEmpty { object["bodyValues"] = .object(bodyValues) }
        if !attachments.isEmpty {
            object["attachments"] = .array(
                attachments.map {
                    .compact([
                        "blobId": .string($0.blobId.encoded), "name": .string($0.name), "type": .string($0.type),
                        "disposition": .string($0.isInline ? "inline" : "attachment"), "cid": $0.cid.map { .string($0) },
                    ])
                }
            )
        }
        return .object(object)
    }
}

/// A patch for `Email/set` update, in the JSON Pointer form of RFC 8620 section 5.3.
public struct EmailPatch: Equatable, Sendable {
    public private(set) var changes: [String: JSONValue] = [:]

    public init() {}

    /// `~` and `/` in a key are escaped (RFC 6901); mailbox ids contain `~`.
    static func pointerToken(_ key: String) -> String {
        key.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
    }

    public func settingKeyword(_ keyword: Keyword, to isSet: Bool) -> EmailPatch {
        var copy = self
        copy.changes["keywords/\(Self.pointerToken(keyword.rawValue))"] = isSet ? true : .null
        return copy
    }

    /// Moves the message: the server allows exactly one mailbox per message.
    public func moving(to mailbox: MailboxRef) -> EmailPatch {
        var copy = self
        copy.changes["mailboxIds"] = [mailbox.encoded: true]
        return copy
    }

    public func addingToMailbox(_ mailbox: MailboxRef) -> EmailPatch {
        var copy = self
        copy.changes["mailboxIds/\(Self.pointerToken(mailbox.encoded))"] = true
        return copy
    }

    public func removingFromMailbox(_ mailbox: MailboxRef) -> EmailPatch {
        var copy = self
        copy.changes["mailboxIds/\(Self.pointerToken(mailbox.encoded))"] = .null
        return copy
    }

    var json: JSONValue { .object(changes) }
}

public struct EmailSet: JMAPMethod {
    public typealias Response = JMAPSetResponse<JMAPEmail>
    public static let name = "Email/set"
    public static let capabilities = [JMAPCapability.mail]
    public static let isReadOnly = false

    public var ifInState: String?
    /// Drafts by creation id. Other calls can refer to the new email as `#creationId`.
    public var create: [String: EmailDraft]
    public var update: [String: EmailPatch]
    public var destroy: [String]

    public init(
        ifInState: String? = nil, create: [String: EmailDraft] = [:], update: [String: EmailPatch] = [:],
        destroy: [String] = []
    ) {
        self.ifInState = ifInState
        self.create = create
        self.update = update
        self.destroy = destroy
    }

    public func arguments() -> [String: JSONValue] {
        setArguments(
            ifInState: ifInState, create: create.mapValues(\.json), update: update.mapValues(\.json), destroy: destroy
        )
    }

    public func split(limits: JMAPLimits) -> [EmailSet] {
        let chunks = chunkSet(
            create: Array(create.keys), update: Array(update.keys), destroy: destroy, limit: limits.maxObjectsInSet
        )
        return chunks.enumerated().map { index, chunk in
            EmailSet(
                ifInState: index == 0 ? ifInState : nil, create: create.restricted(to: chunk.create),
                update: update.restricted(to: chunk.update), destroy: chunk.destroy
            )
        }
    }

    public static func merge(_ parts: [Response]) -> Response { Response.merge(parts) }
}

// MARK: Email/import

public struct EmailImportItem: Equatable, Sendable {
    /// An upload (`BlobRef.Kind.upload`) holding the RFC 5322 message.
    public var blobId: BlobRef
    /// A Drafts mailbox: the server imports drafts only.
    public var mailbox: MailboxRef
    public var keywords: Set<Keyword>
    public var receivedAt: Date?

    public init(blobId: BlobRef, mailbox: MailboxRef, keywords: Set<Keyword> = [], receivedAt: Date? = nil) {
        self.blobId = blobId
        self.mailbox = mailbox
        self.keywords = keywords
        self.receivedAt = receivedAt
    }

    var json: JSONValue {
        .compact([
            "blobId": .string(blobId.encoded), "mailboxIds": [mailbox.encoded: true],
            "keywords": .object(Dictionary(uniqueKeysWithValues: keywords.map { ($0.rawValue, JSONValue.bool(true)) })),
            "receivedAt": receivedAt.map { .string(JMAPCoding.string(from: $0)) },
        ])
    }
}

public struct EmailImported: Decodable, Equatable, Sendable {
    public var id: String
    public var blobId: BlobRef
    public var threadId: String
    public var size: Int
}

public struct EmailImportResponse: Decodable, Sendable {
    public var accountId: String
    public var oldState: String?
    public var newState: String?
    public var created: [String: EmailImported]
    public var notCreated: [String: JMAPSetError]

    enum CodingKeys: String, CodingKey { case accountId, oldState, newState, created, notCreated }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accountId = try container.decode(String.self, forKey: .accountId)
        oldState = try container.decodeIfPresent(String.self, forKey: .oldState)
        newState = try container.decodeIfPresent(String.self, forKey: .newState)
        created = try container.decodeIfPresent([String: EmailImported].self, forKey: .created) ?? [:]
        notCreated = try container.decodeIfPresent([String: JMAPSetError].self, forKey: .notCreated) ?? [:]
    }

    static func merge(_ parts: [Self]) -> Self {
        var result = parts[0]
        result.newState = parts[parts.count - 1].newState
        for part in parts.dropFirst() {
            result.created.merge(part.created) { _, new in new }
            result.notCreated.merge(part.notCreated) { _, new in new }
        }
        return result
    }
}

public struct EmailImport: JMAPMethod {
    public typealias Response = EmailImportResponse
    public static let name = "Email/import"
    public static let capabilities = [JMAPCapability.mail]
    public static let isReadOnly = false

    public var ifInState: String?
    public var emails: [String: EmailImportItem]

    public init(ifInState: String? = nil, emails: [String: EmailImportItem]) {
        self.ifInState = ifInState
        self.emails = emails
    }

    public func arguments() -> [String: JSONValue] {
        var arguments: [String: JSONValue] = ["emails": .object(emails.mapValues(\.json))]
        if let ifInState { arguments["ifInState"] = .string(ifInState) }
        return arguments
    }

    public func split(limits: JMAPLimits) -> [EmailImport] {
        let keys = emails.keys.sorted()
        guard keys.count > limits.maxObjectsInSet else { return [self] }
        return stride(from: 0, to: keys.count, by: limits.maxObjectsInSet).enumerated().map { index, offset in
            let chunk = Set(keys[offset..<min(offset + limits.maxObjectsInSet, keys.count)])
            return EmailImport(ifInState: index == 0 ? ifInState : nil, emails: emails.restricted(to: chunk))
        }
    }

    public static func merge(_ parts: [Response]) -> Response { Response.merge(parts) }
}

// MARK: SearchSnippet/get

public struct JMAPSearchSnippet: Decodable, Equatable, Sendable {
    public var emailId: String
    /// HTML with `<mark>` around matches.
    public var subject: String?
    public var preview: String?
}

public struct SearchSnippetResponse: Decodable, Sendable {
    public var accountId: String
    public var list: [JMAPSearchSnippet]
    public var notFound: [String]

    static func merge(_ parts: [Self]) -> Self {
        Self(accountId: parts[0].accountId, list: parts.flatMap(\.list), notFound: parts.flatMap(\.notFound))
    }
}

public struct SearchSnippetGet: JMAPMethod {
    public typealias Response = SearchSnippetResponse
    public static let name = "SearchSnippet/get"
    public static let capabilities = [JMAPCapability.mail]
    public static let isReadOnly = true

    public var filter: EmailFilter?
    public var emailIds: JMAPIDs

    public init(filter: EmailFilter?, emailIds: JMAPIDs) {
        self.filter = filter
        self.emailIds = emailIds
    }

    public func arguments() -> [String: JSONValue] {
        var arguments: [String: JSONValue] = [:]
        emailIds.put(into: &arguments, key: "emailIds")
        if let filter { arguments["filter"] = filter.json }
        return arguments
    }

    public func split(limits: JMAPLimits) -> [SearchSnippetGet] {
        emailIds.chunked(limit: limits.maxObjectsInGet).map { SearchSnippetGet(filter: filter, emailIds: $0) }
    }

    public static func merge(_ parts: [Response]) -> Response { Response.merge(parts) }
}
