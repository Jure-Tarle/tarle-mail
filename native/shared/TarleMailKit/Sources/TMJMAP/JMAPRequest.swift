import Foundation

/// `[name, arguments, callId]` (RFC 8620 section 3.2).
public struct JMAPInvocation: Codable, Equatable, Sendable {
    public var name: String
    public var arguments: JSONValue
    public var callId: String

    public init(name: String, arguments: JSONValue, callId: String) {
        self.name = name
        self.arguments = arguments
        self.callId = callId
    }

    public init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        name = try container.decode(String.self)
        arguments = try container.decode(JSONValue.self)
        callId = try container.decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(name)
        try container.encode(arguments)
        try container.encode(callId)
    }
}

public struct JMAPRequest: Encodable, Equatable, Sendable {
    public var using: [String]
    public var methodCalls: [JMAPInvocation]
    public var createdIds: [String: String]?

    public init(using: [String], methodCalls: [JMAPInvocation], createdIds: [String: String]? = nil) {
        self.using = using
        self.methodCalls = methodCalls
        self.createdIds = createdIds
    }

    enum CodingKeys: String, CodingKey { case using, methodCalls, createdIds }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(using, forKey: .using)
        try container.encode(methodCalls, forKey: .methodCalls)
        try container.encodeIfPresent(createdIds, forKey: .createdIds)
    }
}

/// Back-reference to the result of an earlier call (RFC 8620 section 3.7). Used as `#ids: {resultOf, name, path}`.
public struct ResultReference: Codable, Equatable, Sendable {
    public var resultOf: String
    public var name: String
    public var path: String

    public init(resultOf: String, name: String, path: String) {
        self.resultOf = resultOf
        self.name = name
        self.path = path
    }

    var json: JSONValue {
        ["resultOf": .string(resultOf), "name": .string(name), "path": .string(path)]
    }
}

/// A list of ids that is either given or taken from an earlier call (`ids` or `#ids`).
public enum JMAPIDs: Equatable, Sendable {
    case list([String])
    case reference(ResultReference)

    func put(into arguments: inout [String: JSONValue], key: String = "ids") {
        switch self {
        case .list(let ids): arguments[key] = .strings(ids)
        case .reference(let reference): arguments["#\(key)"] = reference.json
        }
    }

    /// The same ids cut into groups of at most `limit`; a reference cannot be cut.
    func chunked(limit: Int) -> [JMAPIDs] {
        guard case .list(let ids) = self, ids.count > limit else { return [self] }
        return stride(from: 0, to: ids.count, by: limit).map { .list(Array(ids[$0..<min($0 + limit, ids.count)])) }
    }
}

/// A typed JMAP method call. `arguments()` leaves out `accountId`; the client adds it.
public protocol JMAPMethod: Sendable {
    associatedtype Response: Decodable & Sendable
    static var name: String { get }
    /// Capabilities besides core that the call needs in `using`.
    static var capabilities: [String] { get }
    /// Read-only calls may be repeated after a failed transfer.
    static var isReadOnly: Bool { get }
    func arguments() -> [String: JSONValue]
    /// The call cut into calls that respect the server limits. Their responses are joined by ``merge(_:)``.
    func split(limits: JMAPLimits) -> [Self]
    /// Joins the responses of the parts of ``split(limits:)``; `parts` is never empty.
    static func merge(_ parts: [Response]) -> Response
}

extension JMAPMethod {
    public func split(limits: JMAPLimits) -> [Self] { [self] }
    public static func merge(_ parts: [Response]) -> Response { parts[0] }
}

/// Returned by ``JMAPRequestBuilder/add(_:)``; reads the typed result from a ``JMAPResponse``.
public struct JMAPCallHandle<Method: JMAPMethod>: Sendable {
    public let callId: String

    /// A back-reference to this call, for example `path: "/ids"` of a query.
    public func reference(path: String) -> ResultReference {
        ResultReference(resultOf: callId, name: Method.name, path: path)
    }

    /// Back-reference to the ids a query call returned (or the `/created` ids of a changes call).
    public func ids(path: String = "/ids") -> JMAPIDs {
        .reference(reference(path: path))
    }
}

/// Collects calls. Splitting at the server limits and the `accountId` happen when the client executes it.
public struct JMAPRequestBuilder: Sendable {
    struct LogicalCall: Sendable {
        var callId: String
        var name: String
        var capabilities: [String]
        var isReadOnly: Bool
        var references: Set<String>
        var arguments: @Sendable (JMAPLimits) -> [[String: JSONValue]]
    }

    var calls: [LogicalCall] = []

    public init() {}

    public var isEmpty: Bool { calls.isEmpty }

    public mutating func add<Method: JMAPMethod>(_ method: Method) -> JMAPCallHandle<Method> {
        let callId = "c\(calls.count + 1)"
        calls.append(
            LogicalCall(
                callId: callId, name: Method.name, capabilities: Method.capabilities, isReadOnly: Method.isReadOnly,
                references: Self.references(in: method.arguments()),
                arguments: { limits in method.split(limits: limits).map { $0.arguments() } }
            )
        )
        return JMAPCallHandle(callId: callId)
    }

    private static func references(in arguments: [String: JSONValue]) -> Set<String> {
        var result: Set<String> = []
        for (key, value) in arguments where key.hasPrefix("#") {
            if let resultOf = value["resultOf"]?.stringValue { result.insert(resultOf) }
        }
        return result
    }

    // MARK: Planning

    struct PlannedRequest: Equatable {
        var using: [String]
        var invocations: [JMAPInvocation]
        var isReadOnly: Bool
    }

    struct Plan {
        var requests: [PlannedRequest]
        /// Logical call id to the call ids of its parts, in order.
        var partIds: [String: [String]]
    }

    /// Expands the calls to invocations, splits oversized calls, then distributes the invocations over as few
    /// requests as `maxCallsInRequest` allows without separating a call from the call it references.
    func plan(accountId: String, limits: JMAPLimits) throws -> Plan {
        struct Entry {
            var invocation: JMAPInvocation
            var capabilities: [String]
            var isReadOnly: Bool
            var references: Set<String>
        }
        var entries: [Entry] = []
        var partIds: [String: [String]] = [:]
        var split: Set<String> = []
        for call in calls {
            let parts = call.arguments(limits)
            if parts.count > 1 { split.insert(call.callId) }
            let ids = parts.indices.map { $0 == 0 ? call.callId : "\(call.callId).\($0 + 1)" }
            partIds[call.callId] = ids
            for (arguments, id) in zip(parts, ids) {
                var arguments = arguments
                arguments["accountId"] = .string(accountId)
                entries.append(
                    Entry(
                        invocation: JMAPInvocation(name: call.name, arguments: .object(arguments), callId: id),
                        capabilities: call.capabilities, isReadOnly: call.isReadOnly, references: call.references
                    )
                )
            }
        }
        for call in calls {
            if let target = call.references.first(where: split.contains) {
                throw JMAPError.unsplittable(
                    "\(call.callId) references \(target), which exceeds a server limit and has to be split"
                )
            }
        }

        let position = Dictionary(
            entries.enumerated().map { ($1.invocation.callId, $0) }, uniquingKeysWith: { first, _ in first }
        )
        let firstReferenced = entries.map { $0.references.compactMap { position[$0] }.min() }
        let maxCalls = max(1, limits.maxCallsInRequest)

        var requests: [PlannedRequest] = []
        var start = 0
        while start < entries.count {
            var end = min(start + maxCalls, entries.count)
            if end < entries.count {
                // Move the cut back until no later call refers to a call before it.
                while end > start, firstReferenced[end...].contains(where: { ($0 ?? Int.max) < end }) { end -= 1 }
                guard end > start else {
                    throw JMAPError.unsplittable(
                        "Calls from \(entries[start].invocation.callId) depend on each other beyond maxCallsInRequest"
                    )
                }
            }
            let slice = entries[start..<end]
            let capabilities = Set(slice.flatMap(\.capabilities)).union([JMAPCapability.core]).sorted()
            requests.append(
                PlannedRequest(
                    using: capabilities, invocations: slice.map(\.invocation), isReadOnly: slice.allSatisfy(\.isReadOnly)
                )
            )
            start = end
        }
        return Plan(requests: requests, partIds: partIds)
    }
}

/// The joined `methodResponses` of all requests a builder needed.
public struct JMAPResponse: Sendable {
    public let invocations: [JMAPInvocation]
    /// `sessionState` of the last request.
    public let sessionState: String
    public let createdIds: [String: String]
    let partIds: [String: [String]]

    /// The typed result of one call. A failed call throws `JMAPError.method`; the other calls stay readable.
    public func result<Method: JMAPMethod>(of handle: JMAPCallHandle<Method>) throws -> Method.Response {
        guard let ids = partIds[handle.callId], !ids.isEmpty else {
            throw JMAPError.malformedResponse("Handle \(handle.callId) does not belong to this response")
        }
        let parts = try ids.map { id in
            guard let invocation = invocations.first(where: { $0.callId == id && ($0.name == Method.name || $0.name == "error") })
            else { throw JMAPError.malformedResponse("No response for call \(id) (\(Method.name))") }
            if invocation.name == "error" {
                throw JMAPError.method(JMAPMethodError(arguments: invocation.arguments, callId: id))
            }
            return try invocation.arguments.decode(Method.Response.self)
        }
        return Method.merge(parts)
    }

    /// A response the server adds on its own, such as the `Email/set` that follows `EmailSubmission/set`
    /// (RFC 8621 section 7.5). Nil when there is none.
    public func implicit<Response: Decodable, Method: JMAPMethod>(
        _ name: String, of handle: JMAPCallHandle<Method>, as type: Response.Type = Response.self
    ) throws -> Response? {
        guard let invocation = invocations.first(where: { $0.callId == handle.callId && $0.name == name })
        else { return nil }
        return try invocation.arguments.decode(type)
    }
}
