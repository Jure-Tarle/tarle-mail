import Foundation
import TMNetworking

/// Method-level error type (RFC 8620 section 3.6.2 and the method sections). Unknown types are kept as `.other`.
public enum JMAPMethodErrorType: Hashable, Sendable {
    case serverUnavailable, serverFail, serverPartialFail
    case unknownMethod, invalidArguments, invalidResultReference
    case forbidden, accountNotFound, accountNotSupportedByMethod, accountReadOnly
    case requestTooLarge, stateMismatch, anchorNotFound
    case unsupportedSort, unsupportedFilter
    case cannotCalculateChanges, tooManyChanges
    case overQuota
    case other(String)

    private static let known: [String: JMAPMethodErrorType] = [
        "serverUnavailable": .serverUnavailable, "serverFail": .serverFail, "serverPartialFail": .serverPartialFail,
        "unknownMethod": .unknownMethod, "invalidArguments": .invalidArguments,
        "invalidResultReference": .invalidResultReference, "forbidden": .forbidden,
        "accountNotFound": .accountNotFound, "accountNotSupportedByMethod": .accountNotSupportedByMethod,
        "accountReadOnly": .accountReadOnly, "requestTooLarge": .requestTooLarge, "stateMismatch": .stateMismatch,
        "anchorNotFound": .anchorNotFound, "unsupportedSort": .unsupportedSort,
        "unsupportedFilter": .unsupportedFilter, "cannotCalculateChanges": .cannotCalculateChanges,
        "tooManyChanges": .tooManyChanges, "overQuota": .overQuota,
    ]

    public init(rawValue: String) {
        self = Self.known[rawValue] ?? .other(rawValue)
    }

    public var rawValue: String {
        if case .other(let value) = self { return value }
        return Self.known.first { $0.value == self }?.key ?? ""
    }
}

/// An `error` invocation in `methodResponses`.
public struct JMAPMethodError: Error, Equatable, Sendable {
    public var type: JMAPMethodErrorType
    public var description: String?
    public var properties: [String]?
    /// Call id of the failed call (the id the request builder gave the call or one of its split parts).
    public var callId: String

    public init(type: JMAPMethodErrorType, description: String? = nil, properties: [String]? = nil, callId: String) {
        self.type = type
        self.description = description
        self.properties = properties
        self.callId = callId
    }

    init(arguments: JSONValue, callId: String) {
        self.init(
            type: JMAPMethodErrorType(rawValue: arguments["type"]?.stringValue ?? "serverFail"),
            description: arguments["description"]?.stringValue,
            properties: arguments["properties"]?.arrayValue?.compactMap(\.stringValue),
            callId: callId
        )
    }
}

/// Request-level problem details (RFC 8620 section 3.6.1), `urn:ietf:params:jmap:error:*`.
public struct JMAPProblem: Error, Equatable, Sendable, Decodable {
    public static let typePrefix = "urn:ietf:params:jmap:error:"

    public var type: String
    public var status: Int?
    public var detail: String?
    /// For `limit` problems: the name of the exceeded limit, for example `maxCallsInRequest`.
    public var limit: String?

    /// The part after `urn:ietf:params:jmap:error:`, for example `notJSON`, `notRequest`, `limit`.
    public var kind: String {
        type.hasPrefix(Self.typePrefix) ? String(type.dropFirst(Self.typePrefix.count)) : type
    }

    init?(body: Data) {
        guard let problem = try? JSONDecoder().decode(JMAPProblem.self, from: body),
              problem.type.hasPrefix(Self.typePrefix)
        else { return nil }
        self = problem
    }
}

/// An object rejected inside a `/set` or `/import` response (RFC 8620 section 5.3).
public struct JMAPSetError: Error, Equatable, Sendable, Decodable {
    public var type: String
    public var description: String?
    public var properties: [String]?
}

public enum JMAPError: Error, Equatable, Sendable {
    /// Transport or HTTP failure, including `insecureTransport` and 401/403.
    case http(HTTPError)
    /// The server rejected the whole request.
    case problem(JMAPProblem)
    /// One call failed. `cannotCalculateChanges` and `unknownMethod` arrive here.
    case method(JMAPMethodError)
    /// The response is not what the method contract describes.
    case malformedResponse(String)
    case invalidSession(String)
    /// The account has no mail capability.
    case missingMailAccount
    case uploadTooLarge(size: Int, limit: Int)
    case requestTooLarge(size: Int, limit: Int)
    /// Calls cannot be distributed over several requests without breaking a result reference.
    case unsplittable(String)
}

extension JMAPError {
    /// True for a method error that tells the client to drop its state and fetch again.
    public var isCannotCalculateChanges: Bool {
        if case .method(let error) = self, error.type == .cannotCalculateChanges { return true }
        return false
    }

    static func mapping(_ error: HTTPError) -> JMAPError {
        if case .client(_, let body) = error, let problem = JMAPProblem(body: body) { return .problem(problem) }
        return .http(error)
    }
}
