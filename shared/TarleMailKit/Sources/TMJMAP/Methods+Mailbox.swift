import Foundation
import TMModel

// MARK: Mailbox

/// `Mailbox/get`. The server returns every property, so no `properties` list is offered: the result is
/// decoded into ``Mailbox``, which needs them all. `ids: nil` asks for all mailboxes.
public struct MailboxGet: JMAPMethod {
    public typealias Response = JMAPGetResponse<Mailbox>
    public static let name = "Mailbox/get"
    public static let capabilities = [JMAPCapability.mail]
    public static let isReadOnly = true

    public var ids: JMAPIDs?

    public init(ids: JMAPIDs? = nil) {
        self.ids = ids
    }

    public func arguments() -> [String: JSONValue] {
        var arguments: [String: JSONValue] = [:]
        ids?.put(into: &arguments)
        return arguments
    }

    public func split(limits: JMAPLimits) -> [MailboxGet] {
        guard let ids else { return [self] }
        return ids.chunked(limit: limits.maxObjectsInGet).map { MailboxGet(ids: $0) }
    }

    public static func merge(_ parts: [Response]) -> Response { Response.merge(parts) }
}

public struct MailboxFilter: Equatable, Sendable {
    public var parentId: MailboxRef?
    public var name: String?
    public var role: SystemRole?
    public var hasAnyRole: Bool?

    public init(parentId: MailboxRef? = nil, name: String? = nil, role: SystemRole? = nil, hasAnyRole: Bool? = nil) {
        self.parentId = parentId
        self.name = name
        self.role = role
        self.hasAnyRole = hasAnyRole
    }

    var json: JSONValue {
        .compact([
            "parentId": parentId.map { .string($0.encoded) }, "name": name.map { .string($0) },
            "role": role.map { .string($0.rawValue) }, "hasAnyRole": hasAnyRole.map { .bool($0) },
        ])
    }
}

public struct MailboxQuery: JMAPMethod {
    public typealias Response = JMAPQueryResponse
    public static let name = "Mailbox/query"
    public static let capabilities = [JMAPCapability.mail]
    public static let isReadOnly = true

    public var filter: MailboxFilter?
    public var position: Int?
    public var limit: Int?

    public init(filter: MailboxFilter? = nil, position: Int? = nil, limit: Int? = nil) {
        self.filter = filter
        self.position = position
        self.limit = limit
    }

    public func arguments() -> [String: JSONValue] {
        var arguments: [String: JSONValue] = [:]
        if let filter { arguments["filter"] = filter.json }
        if let position { arguments["position"] = .int(position) }
        if let limit { arguments["limit"] = .int(limit) }
        return arguments
    }
}

public struct MailboxChanges: JMAPMethod {
    public typealias Response = JMAPChangesResponse
    public static let name = "Mailbox/changes"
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

/// Folders only: the server creates, renames and deletes user folders directly below a mailbox.
public struct MailboxCreate: Equatable, Sendable {
    public var name: String
    /// The top-level mailbox (`MailboxRef.account`) the folder goes into.
    public var parentId: MailboxRef

    public init(name: String, parentId: MailboxRef) {
        self.name = name
        self.parentId = parentId
    }

    var json: JSONValue { ["name": .string(name), "parentId": .string(parentId.encoded)] }
}

public struct MailboxCreated: Decodable, Equatable, Sendable {
    public var id: String
}

public struct MailboxSet: JMAPMethod {
    public typealias Response = JMAPSetResponse<MailboxCreated>
    public static let name = "Mailbox/set"
    public static let capabilities = [JMAPCapability.mail]
    public static let isReadOnly = false

    public var ifInState: String?
    public var create: [String: MailboxCreate]
    /// New names, keyed by mailbox id.
    public var rename: [String: String]
    public var destroy: [String]
    /// Move the mail of a destroyed folder to Trash instead of failing with `mailboxHasEmail`.
    public var onDestroyRemoveEmails: Bool

    public init(
        ifInState: String? = nil, create: [String: MailboxCreate] = [:], rename: [String: String] = [:],
        destroy: [String] = [], onDestroyRemoveEmails: Bool = false
    ) {
        self.ifInState = ifInState
        self.create = create
        self.rename = rename
        self.destroy = destroy
        self.onDestroyRemoveEmails = onDestroyRemoveEmails
    }

    public func arguments() -> [String: JSONValue] {
        var arguments = setArguments(
            ifInState: ifInState, create: create.mapValues(\.json),
            update: rename.mapValues { ["name": .string($0)] }, destroy: destroy
        )
        if onDestroyRemoveEmails { arguments["onDestroyRemoveEmails"] = true }
        return arguments
    }

    public func split(limits: JMAPLimits) -> [MailboxSet] {
        let chunks = chunkSet(
            create: Array(create.keys), update: Array(rename.keys), destroy: destroy, limit: limits.maxObjectsInSet
        )
        return chunks.enumerated().map { index, chunk in
            MailboxSet(
                ifInState: index == 0 ? ifInState : nil, create: create.restricted(to: chunk.create),
                rename: rename.restricted(to: chunk.update), destroy: chunk.destroy,
                onDestroyRemoveEmails: onDestroyRemoveEmails
            )
        }
    }

    public static func merge(_ parts: [Response]) -> Response { Response.merge(parts) }
}

// MARK: Thread

public struct JMAPThread: Decodable, Equatable, Sendable, Identifiable {
    public var id: String
    /// Email ids, oldest first.
    public var emailIds: [String]
}

public struct ThreadGet: JMAPMethod {
    public typealias Response = JMAPGetResponse<JMAPThread>
    public static let name = "Thread/get"
    public static let capabilities = [JMAPCapability.mail]
    public static let isReadOnly = true

    public var ids: JMAPIDs

    public init(ids: JMAPIDs) {
        self.ids = ids
    }

    public func arguments() -> [String: JSONValue] {
        var arguments: [String: JSONValue] = [:]
        ids.put(into: &arguments)
        return arguments
    }

    public func split(limits: JMAPLimits) -> [ThreadGet] {
        ids.chunked(limit: limits.maxObjectsInGet).map { ThreadGet(ids: $0) }
    }

    public static func merge(_ parts: [Response]) -> Response { Response.merge(parts) }
}

public struct ThreadChanges: JMAPMethod {
    public typealias Response = JMAPChangesResponse
    public static let name = "Thread/changes"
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
