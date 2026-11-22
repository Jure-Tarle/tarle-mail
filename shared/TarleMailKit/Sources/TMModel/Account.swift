import Foundation

/// Kind of API key an account signs in with (`GET /api/v1/me`, plans/05 B1).
public enum KeyKind: String, Hashable, Codable, Sendable {
    /// Issued by `POST /api/auth/device`.
    case device
    /// App password created in the web app; JMAP mail only.
    case legacy
}

public struct Account: Hashable, Codable, Sendable, Identifiable {
    public var id: AccountID
    public var serverURL: URL
    public var email: String
    public var displayName: String?
    public var keyKind: KeyKind
    /// Scopes granted to the key, for example `jmap`, `drive`, `admin:users`.
    public var scopes: Set<String>

    public init(id: AccountID, serverURL: URL, email: String, displayName: String? = nil, keyKind: KeyKind, scopes: Set<String>) {
        self.id = id
        self.serverURL = serverURL
        self.email = email
        self.displayName = displayName
        self.keyKind = keyKind
        self.scopes = scopes
    }
}
