import Foundation
import TMModel

// MARK: Identity

public struct IdentityGet: JMAPMethod {
    public typealias Response = JMAPGetResponse<Identity>
    public static let name = "Identity/get"
    public static let capabilities = [JMAPCapability.submission]
    public static let isReadOnly = true

    /// Nil asks for all identities.
    public var ids: JMAPIDs?

    public init(ids: JMAPIDs? = nil) {
        self.ids = ids
    }

    public func arguments() -> [String: JSONValue] {
        var arguments: [String: JSONValue] = [:]
        ids?.put(into: &arguments)
        return arguments
    }

    public func split(limits: JMAPLimits) -> [IdentityGet] {
        guard let ids else { return [self] }
        return ids.chunked(limit: limits.maxObjectsInGet).map { IdentityGet(ids: $0) }
    }

    public static func merge(_ parts: [Response]) -> Response { Response.merge(parts) }
}

/// The server derives identities from the account's addresses and answers `cannotCalculateChanges` here.
/// Callers fetch all identities again instead.
public struct IdentityChanges: JMAPMethod {
    public typealias Response = JMAPChangesResponse
    public static let name = "Identity/changes"
    public static let capabilities = [JMAPCapability.submission]
    public static let isReadOnly = true

    public var sinceState: String

    public init(sinceState: String) {
        self.sinceState = sinceState
    }

    public func arguments() -> [String: JSONValue] {
        ["sinceState": .string(sinceState)]
    }
}

/// The server rejects every create, update and destroy with `forbidden` in `notCreated`/`notUpdated`/`notDestroyed`.
public struct IdentitySet: JMAPMethod {
    public typealias Response = JMAPSetResponse<JSONValue>
    public static let name = "Identity/set"
    public static let capabilities = [JMAPCapability.submission]
    public static let isReadOnly = false

    public var ifInState: String?
    public var create: [String: JSONValue]
    public var update: [String: JSONValue]
    public var destroy: [String]

    public init(
        ifInState: String? = nil, create: [String: JSONValue] = [:], update: [String: JSONValue] = [:],
        destroy: [String] = []
    ) {
        self.ifInState = ifInState
        self.create = create
        self.update = update
        self.destroy = destroy
    }

    public func arguments() -> [String: JSONValue] {
        setArguments(ifInState: ifInState, create: create, update: update, destroy: destroy)
    }

    public func split(limits: JMAPLimits) -> [IdentitySet] {
        let chunks = chunkSet(
            create: Array(create.keys), update: Array(update.keys), destroy: destroy, limit: limits.maxObjectsInSet
        )
        return chunks.enumerated().map { index, chunk in
            IdentitySet(
                ifInState: index == 0 ? ifInState : nil, create: create.restricted(to: chunk.create),
                update: update.restricted(to: chunk.update), destroy: chunk.destroy
            )
        }
    }

    public static func merge(_ parts: [Response]) -> Response { Response.merge(parts) }
}

// MARK: EmailSubmission

public struct JMAPEmailSubmission: Decodable, Equatable, Sendable, Identifiable {
    public var id: String
    public var identityId: IdentityID
    public var emailId: String
    public var threadId: String
    public var sendAt: Date?
    /// `final` once the server has sent the message.
    public var undoStatus: String
}

public struct EmailSubmissionGet: JMAPMethod {
    public typealias Response = JMAPGetResponse<JMAPEmailSubmission>
    public static let name = "EmailSubmission/get"
    public static let capabilities = [JMAPCapability.mail, JMAPCapability.submission]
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

    public func split(limits: JMAPLimits) -> [EmailSubmissionGet] {
        ids.chunked(limit: limits.maxObjectsInGet).map { EmailSubmissionGet(ids: $0) }
    }

    public static func merge(_ parts: [Response]) -> Response { Response.merge(parts) }
}

/// The server ignores filter and sort and lists nothing yet; `total` is 0.
public struct EmailSubmissionQuery: JMAPMethod {
    public typealias Response = JMAPQueryResponse
    public static let name = "EmailSubmission/query"
    public static let capabilities = [JMAPCapability.mail, JMAPCapability.submission]
    public static let isReadOnly = true

    public var position: Int?
    public var limit: Int?

    public init(position: Int? = nil, limit: Int? = nil) {
        self.position = position
        self.limit = limit
    }

    public func arguments() -> [String: JSONValue] {
        var arguments: [String: JSONValue] = [:]
        if let position { arguments["position"] = .int(position) }
        if let limit { arguments["limit"] = .int(limit) }
        return arguments
    }
}

/// The server always answers `cannotCalculateChanges`.
public struct EmailSubmissionChanges: JMAPMethod {
    public typealias Response = JMAPChangesResponse
    public static let name = "EmailSubmission/changes"
    public static let capabilities = [JMAPCapability.mail, JMAPCapability.submission]
    public static let isReadOnly = true

    public var sinceState: String

    public init(sinceState: String) {
        self.sinceState = sinceState
    }

    public func arguments() -> [String: JSONValue] {
        ["sinceState": .string(sinceState)]
    }
}

public struct EmailSubmissionCreate: Equatable, Sendable {
    public var identityId: IdentityID
    /// An email id, or `#creationId` of an `Email/set` create in the same request.
    public var emailId: String

    public init(identityId: IdentityID, emailId: String) {
        self.identityId = identityId
        self.emailId = emailId
    }

    var json: JSONValue { ["identityId": .string(identityId.encoded), "emailId": .string(emailId)] }
}

/// Sends drafts. The server sends at once, removes the draft and reports it as destroyed with an `Email/set`
/// response of its own (``JMAPResponse/implicit(_:of:as:)``), so `onSuccessUpdateEmail` and
/// `onSuccessDestroyEmail` are sent as RFC 8621 section 7.5 defines them but the server does not read them.
public struct EmailSubmissionSet: JMAPMethod {
    public typealias Response = JMAPSetResponse<JMAPEmailSubmission>
    public static let name = "EmailSubmission/set"
    public static let capabilities = [JMAPCapability.mail, JMAPCapability.submission]
    public static let isReadOnly = false

    public var ifInState: String?
    public var create: [String: EmailSubmissionCreate]
    /// Keyed by `#creationId` of a submission.
    public var onSuccessUpdateEmail: [String: EmailPatch]
    public var onSuccessDestroyEmail: [String]

    public init(
        ifInState: String? = nil, create: [String: EmailSubmissionCreate],
        onSuccessUpdateEmail: [String: EmailPatch] = [:], onSuccessDestroyEmail: [String] = []
    ) {
        self.ifInState = ifInState
        self.create = create
        self.onSuccessUpdateEmail = onSuccessUpdateEmail
        self.onSuccessDestroyEmail = onSuccessDestroyEmail
    }

    public func arguments() -> [String: JSONValue] {
        var arguments = setArguments(ifInState: ifInState, create: create.mapValues(\.json), update: [:], destroy: [])
        if !onSuccessUpdateEmail.isEmpty { arguments["onSuccessUpdateEmail"] = .object(onSuccessUpdateEmail.mapValues(\.json)) }
        if !onSuccessDestroyEmail.isEmpty { arguments["onSuccessDestroyEmail"] = .strings(onSuccessDestroyEmail) }
        return arguments
    }

    public func split(limits: JMAPLimits) -> [EmailSubmissionSet] {
        let keys = create.keys.sorted()
        guard keys.count > limits.maxObjectsInSet else { return [self] }
        return stride(from: 0, to: keys.count, by: limits.maxObjectsInSet).enumerated().map { index, offset in
            let chunk = Set(keys[offset..<min(offset + limits.maxObjectsInSet, keys.count)])
            let updates = onSuccessUpdateEmail.filter { chunk.contains(String($0.key.dropFirst())) }
            return EmailSubmissionSet(
                ifInState: index == 0 ? ifInState : nil, create: create.restricted(to: chunk),
                onSuccessUpdateEmail: updates, onSuccessDestroyEmail: index == 0 ? onSuccessDestroyEmail : []
            )
        }
    }

    public static func merge(_ parts: [Response]) -> Response { Response.merge(parts) }
}
