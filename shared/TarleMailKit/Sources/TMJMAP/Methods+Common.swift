import Foundation
import TMModel

// MARK: Standard responses (RFC 8620 sections 5.1 to 5.6)

public struct JMAPGetResponse<Object: Decodable & Sendable>: Decodable, Sendable {
    public var accountId: String
    public var state: String
    public var list: [Object]
    public var notFound: [String]

    static func merge(_ parts: [Self]) -> Self {
        Self(
            accountId: parts[0].accountId, state: parts[0].state, list: parts.flatMap(\.list),
            notFound: parts.flatMap(\.notFound)
        )
    }
}

public struct JMAPChangesResponse: Decodable, Equatable, Sendable {
    public var accountId: String
    public var oldState: String
    public var newState: String
    public var hasMoreChanges: Bool
    public var created: [String]
    public var updated: [String]
    public var destroyed: [String]
}

public struct JMAPQueryResponse: Decodable, Equatable, Sendable {
    public var accountId: String
    public var queryState: String
    public var canCalculateChanges: Bool
    public var position: Int
    public var ids: [String]
    public var total: Int?

    static func merge(_ parts: [Self]) -> Self {
        var result = parts[0]
        result.ids = parts.flatMap(\.ids)
        return result
    }
}

public struct JMAPQueryChangesResponse: Decodable, Equatable, Sendable {
    public struct Added: Decodable, Equatable, Sendable {
        public var id: String
        public var index: Int
    }

    public var accountId: String
    public var oldQueryState: String
    public var newQueryState: String
    public var total: Int?
    public var removed: [String]
    public var added: [Added]
}

public struct JMAPSetResponse<Created: Decodable & Sendable>: Decodable, Sendable {
    public var accountId: String
    public var oldState: String?
    public var newState: String?
    public var created: [String: Created]
    /// Update results keyed by id; the value is `null` or the properties the server changed on its own.
    public var updated: [String: JSONValue]
    public var destroyed: [String]
    public var notCreated: [String: JMAPSetError]
    public var notUpdated: [String: JMAPSetError]
    public var notDestroyed: [String: JMAPSetError]

    enum CodingKeys: String, CodingKey {
        case accountId, oldState, newState, created, updated, destroyed, notCreated, notUpdated, notDestroyed
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accountId = try container.decode(String.self, forKey: .accountId)
        oldState = try container.decodeIfPresent(String.self, forKey: .oldState)
        newState = try container.decodeIfPresent(String.self, forKey: .newState)
        created = try container.decodeIfPresent([String: Created].self, forKey: .created) ?? [:]
        updated = try container.decodeIfPresent([String: JSONValue].self, forKey: .updated) ?? [:]
        destroyed = try container.decodeIfPresent([String].self, forKey: .destroyed) ?? []
        notCreated = try container.decodeIfPresent([String: JMAPSetError].self, forKey: .notCreated) ?? [:]
        notUpdated = try container.decodeIfPresent([String: JMAPSetError].self, forKey: .notUpdated) ?? [:]
        notDestroyed = try container.decodeIfPresent([String: JMAPSetError].self, forKey: .notDestroyed) ?? [:]
    }

    /// Parts run one after the other in one request: the first one's old state and the last one's new state frame all.
    static func merge(_ parts: [Self]) -> Self {
        var result = parts[0]
        result.newState = parts[parts.count - 1].newState
        for part in parts.dropFirst() {
            result.created.merge(part.created) { _, new in new }
            result.updated.merge(part.updated) { _, new in new }
            result.destroyed += part.destroyed
            result.notCreated.merge(part.notCreated) { _, new in new }
            result.notUpdated.merge(part.notUpdated) { _, new in new }
            result.notDestroyed.merge(part.notDestroyed) { _, new in new }
        }
        return result
    }
}

// MARK: Set splitting

/// Which objects of one `/set` call go into which part. Create and update keys are sorted so the order is stable.
struct SetChunk {
    var create: Set<String>
    var update: Set<String>
    var destroy: [String]
}

func chunkSet(create: [String], update: [String], destroy: [String], limit: Int) -> [SetChunk] {
    let total = create.count + update.count + destroy.count
    guard total > limit else { return [SetChunk(create: Set(create), update: Set(update), destroy: destroy)] }
    enum Item { case create(String), update(String), destroy(String) }
    let items = create.sorted().map(Item.create) + update.sorted().map(Item.update) + destroy.map(Item.destroy)
    return stride(from: 0, to: items.count, by: limit).map { offset in
        var chunk = SetChunk(create: [], update: [], destroy: [])
        for item in items[offset..<min(offset + limit, items.count)] {
            switch item {
            case .create(let key): chunk.create.insert(key)
            case .update(let key): chunk.update.insert(key)
            case .destroy(let id): chunk.destroy.append(id)
            }
        }
        return chunk
    }
}

extension Dictionary {
    func restricted(to keys: Set<Key>) -> [Key: Value] {
        filter { keys.contains($0.key) }
    }
}

/// `ifInState` guards the first part only: later parts would see the state the first one produced.
func setArguments(
    ifInState: String?, create: [String: JSONValue], update: [String: JSONValue], destroy: [String]
) -> [String: JSONValue] {
    var arguments: [String: JSONValue] = [:]
    if let ifInState { arguments["ifInState"] = .string(ifInState) }
    if !create.isEmpty { arguments["create"] = .object(create) }
    if !update.isEmpty { arguments["update"] = .object(update) }
    if !destroy.isEmpty { arguments["destroy"] = .strings(destroy) }
    return arguments
}

// MARK: Filters and sorting

/// A condition that can sit in a filter tree.
public protocol JMAPFilterCondition: Sendable {
    var json: JSONValue { get }
}

/// A filter tree (RFC 8620 section 5.5): conditions combined with AND, OR and NOT.
public indirect enum JMAPFilter<Condition: JMAPFilterCondition>: Sendable {
    case condition(Condition)
    case and([JMAPFilter])
    case or([JMAPFilter])
    /// Matches when the child does not. The server evaluates `NOT` as the negation of the AND of its children,
    /// so only a single child has the same meaning here and in RFC 8620 (none of the children).
    case not(JMAPFilter)

    var json: JSONValue {
        switch self {
        case .condition(let condition): condition.json
        case .and(let children): ["operator": "AND", "conditions": .array(children.map(\.json))]
        case .or(let children): ["operator": "OR", "conditions": .array(children.map(\.json))]
        case .not(let child): ["operator": "NOT", "conditions": .array([child.json])]
        }
    }
}

/// `Email/query` and `SearchSnippet/get` filter conditions the server's `email-query.ts` evaluates.
public struct EmailFilterCondition: JMAPFilterCondition, Equatable {
    public var inMailbox: MailboxRef?
    public var inMailboxOtherThan: [MailboxRef]?
    public var before: Date?
    public var after: Date?
    public var minSize: Int?
    public var maxSize: Int?
    public var hasKeyword: Keyword?
    public var notKeyword: Keyword?
    public var from: String?
    public var to: String?
    public var cc: String?
    public var bcc: String?
    public var subject: String?
    public var text: String?
    public var body: String?
    public var hasAttachment: Bool?
    /// `[name]` or `[name, value]`. The server answers `Message-ID`, `In-Reply-To` and `References`.
    public var header: [String]?

    public init(
        inMailbox: MailboxRef? = nil, inMailboxOtherThan: [MailboxRef]? = nil, before: Date? = nil, after: Date? = nil,
        minSize: Int? = nil, maxSize: Int? = nil, hasKeyword: Keyword? = nil, notKeyword: Keyword? = nil,
        from: String? = nil, to: String? = nil, cc: String? = nil, bcc: String? = nil, subject: String? = nil,
        text: String? = nil, body: String? = nil, hasAttachment: Bool? = nil, header: [String]? = nil
    ) {
        self.inMailbox = inMailbox
        self.inMailboxOtherThan = inMailboxOtherThan
        self.before = before
        self.after = after
        self.minSize = minSize
        self.maxSize = maxSize
        self.hasKeyword = hasKeyword
        self.notKeyword = notKeyword
        self.from = from
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.text = text
        self.body = body
        self.hasAttachment = hasAttachment
        self.header = header
    }

    /// Finds a message by its `Message-ID`, for example a draft after a timeout (plans/03 section 5, rule 3).
    public static func messageID(_ value: String) -> EmailFilterCondition {
        EmailFilterCondition(header: ["Message-ID", value])
    }

    public var json: JSONValue {
        .compact([
            "inMailbox": inMailbox.map { .string($0.encoded) },
            "inMailboxOtherThan": inMailboxOtherThan.map { .strings($0.map(\.encoded)) },
            "before": before.map { .string(JMAPCoding.string(from: $0)) },
            "after": after.map { .string(JMAPCoding.string(from: $0)) },
            "minSize": minSize.map { .int($0) },
            "maxSize": maxSize.map { .int($0) },
            "hasKeyword": hasKeyword.map { .string($0.rawValue) },
            "notKeyword": notKeyword.map { .string($0.rawValue) },
            "from": from.map { .string($0) },
            "to": to.map { .string($0) },
            "cc": cc.map { .string($0) },
            "bcc": bcc.map { .string($0) },
            "subject": subject.map { .string($0) },
            "text": text.map { .string($0) },
            "body": body.map { .string($0) },
            "hasAttachment": hasAttachment.map { .bool($0) },
            "header": header.map { .strings($0) },
        ])
    }
}

public typealias EmailFilter = JMAPFilter<EmailFilterCondition>

public struct JMAPComparator: Equatable, Sendable {
    public var property: String
    public var isAscending: Bool
    /// For `hasKeyword` and the thread variants.
    public var keyword: Keyword?

    public init(property: String, isAscending: Bool = false, keyword: Keyword? = nil) {
        self.property = property
        self.isAscending = isAscending
        self.keyword = keyword
    }

    public static func receivedAt(ascending: Bool = false) -> JMAPComparator {
        JMAPComparator(property: "receivedAt", isAscending: ascending)
    }

    var json: JSONValue {
        .compact([
            "property": .string(property), "isAscending": .bool(isAscending),
            "keyword": keyword.map { .string($0.rawValue) },
        ])
    }
}
