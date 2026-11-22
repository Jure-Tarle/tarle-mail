import Foundation
import TMModel
import TMNetworking

/// What the app keeps per account: the API key and its metadata. Never the password.
public struct AccountCredential: Codable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var key: String
    /// Server-side key id (device keys; an app password does not expose one).
    public var keyId: String?
    public var keyKind: KeyKind
    public var email: String
    public var scopes: Set<String>
    public var sessionURL: URL

    public init(key: String, keyId: String?, keyKind: KeyKind, email: String, scopes: Set<String>, sessionURL: URL) {
        self.key = key
        self.keyId = keyId
        self.keyKind = keyKind
        self.email = email
        self.scopes = scopes
        self.sessionURL = sessionURL
    }

    /// Origin of ``sessionURL``: where the `/api/...` routes live.
    public var serverURL: URL {
        var components = URLComponents()
        components.scheme = sessionURL.scheme
        components.host = sessionURL.host()
        components.port = sessionURL.port
        return components.url ?? sessionURL
    }

    public var bearer: Credential { Credential(bearerKey: key) }

    public var description: String { "AccountCredential(\(keyKind.rawValue), <redacted>)" }
    public var debugDescription: String { description }
}
