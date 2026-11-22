import Foundation
import TMModel

public enum JMAPCapability {
    public static let core = "urn:ietf:params:jmap:core"
    public static let mail = "urn:ietf:params:jmap:mail"
    public static let submission = "urn:ietf:params:jmap:submission"
}

/// Server limits. The values are the ones `src/lib/jmap/constants.ts` enforces and serve as fallback
/// when the session does not announce a limit.
public struct JMAPLimits: Equatable, Sendable {
    public var maxCallsInRequest: Int
    public var maxObjectsInGet: Int
    public var maxObjectsInSet: Int
    /// Not part of RFC 8620 and not in the server's session: `Email/query` never returns more ids per call.
    public var maxQueryLimit: Int
    public var maxSizeUpload: Int
    public var maxSizeRequest: Int

    public init(
        maxCallsInRequest: Int = 32, maxObjectsInGet: Int = 200, maxObjectsInSet: Int = 100,
        maxQueryLimit: Int = 250, maxSizeUpload: Int = 10 * 1024 * 1024, maxSizeRequest: Int = 10 * 1024 * 1024
    ) {
        self.maxCallsInRequest = maxCallsInRequest
        self.maxObjectsInGet = maxObjectsInGet
        self.maxObjectsInSet = maxObjectsInSet
        self.maxQueryLimit = maxQueryLimit
        self.maxSizeUpload = maxSizeUpload
        self.maxSizeRequest = maxSizeRequest
    }

    public static let fallback = JMAPLimits()

    /// Reads the `urn:ietf:params:jmap:core` capability; positive integers override the fallback.
    init(core: JSONValue?) {
        var limits = JMAPLimits.fallback
        func positive(_ key: String) -> Int? {
            core?[key]?.intValue.flatMap { $0 > 0 ? $0 : nil }
        }
        limits.maxCallsInRequest = positive("maxCallsInRequest") ?? limits.maxCallsInRequest
        limits.maxObjectsInGet = positive("maxObjectsInGet") ?? limits.maxObjectsInGet
        limits.maxObjectsInSet = positive("maxObjectsInSet") ?? limits.maxObjectsInSet
        limits.maxQueryLimit = positive("maxQueryLimit") ?? limits.maxQueryLimit
        limits.maxSizeUpload = positive("maxSizeUpload") ?? limits.maxSizeUpload
        limits.maxSizeRequest = positive("maxSizeRequest") ?? limits.maxSizeRequest
        self = limits
    }
}

public struct JMAPAccount: Codable, Equatable, Sendable {
    public var name: String
    public var isPersonal: Bool
    public var isReadOnly: Bool
    public var accountCapabilities: [String: JSONValue]
}

/// The Session object (RFC 8620 section 2). URL templates stay strings until they are expanded.
public struct JMAPSession: Codable, Equatable, Sendable {
    public var capabilities: [String: JSONValue]
    public var accounts: [String: JMAPAccount]
    public var primaryAccounts: [String: String]
    public var username: String
    public var apiUrl: URL
    public var downloadUrl: String
    public var uploadUrl: String
    public var eventSourceUrl: String
    public var state: String

    public var limits: JMAPLimits {
        JMAPLimits(core: capabilities[JMAPCapability.core])
    }

    /// The account JMAP mail calls address. Equals ``AccountID`` of the Tarle Mail account.
    public func mailAccountID() throws -> String {
        guard let id = primaryAccounts[JMAPCapability.mail] else { throw JMAPError.missingMailAccount }
        return id
    }

    // MARK: URL templates (RFC 6570 simple expansion, as the server writes them)

    public func downloadURL(accountId: String, blob: BlobRef, name: String, type: String) throws -> URL {
        try Self.expand(downloadUrl, ["accountId": accountId, "blobId": blob.encoded, "name": name, "type": type])
    }

    public func uploadURL(accountId: String) throws -> URL {
        try Self.expand(uploadUrl, ["accountId": accountId])
    }

    public func eventSourceURL(types: [String], pingSeconds: Int) throws -> URL {
        try Self.expand(
            eventSourceUrl, ["types": types.joined(separator: ","), "closeafter": "no", "ping": String(pingSeconds)]
        )
    }

    private static let allowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~*,"
    )

    static func expand(_ template: String, _ values: [String: String]) throws -> URL {
        var result = ""
        var rest = template[...]
        while let open = rest.firstIndex(of: "{") {
            result += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "}") else {
                throw JMAPError.invalidSession("Unterminated variable in URL template")
            }
            let name = String(rest[rest.index(after: open)..<close])
            guard let value = values[name] else {
                throw JMAPError.invalidSession("Unknown variable {\(name)} in URL template")
            }
            result += value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
            rest = rest[rest.index(after: close)...]
        }
        result += rest
        guard let url = URL(string: result) else { throw JMAPError.invalidSession("Invalid URL: \(template)") }
        return url
    }

    /// Credentials go to every URL the session announces, so all of them must stay on the server's origin.
    func validateOrigin(matching server: URL) throws {
        guard let expected = Self.origin(of: server.absoluteString) else {
            throw JMAPError.invalidSession("Server URL has no origin")
        }
        for (label, value) in [
            ("apiUrl", apiUrl.absoluteString), ("downloadUrl", downloadUrl), ("uploadUrl", uploadUrl),
            ("eventSourceUrl", eventSourceUrl),
        ] where Self.origin(of: value) != expected {
            throw JMAPError.invalidSession("\(label) points to another origin than the server")
        }
    }

    /// `scheme://host:port` in lowercase with the default port made explicit. Works on templates with `{}`.
    static func origin(of string: String) -> String? {
        guard let schemeEnd = string.range(of: "://") else { return nil }
        let scheme = string[..<schemeEnd.lowerBound].lowercased()
        let afterScheme = string[schemeEnd.upperBound...]
        let authority = afterScheme.prefix { !"/?#".contains($0) }.lowercased()
        guard !authority.isEmpty, !authority.contains("@") else { return nil }
        let defaultPort = scheme == "https" ? "443" : scheme == "http" ? "80" : ""
        if let colon = authority.lastIndex(of: ":"), !authority.hasSuffix("]") {
            let port = authority[authority.index(after: colon)...]
            return "\(scheme)://\(authority[..<colon]):\(port)"
        }
        return "\(scheme)://\(authority):\(defaultPort)"
    }
}
