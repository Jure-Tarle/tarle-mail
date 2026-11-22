import TMModel
import TMNetworking

public struct SignedInAccount: Equatable, Sendable {
    public var account: Account
    public var profile: MeProfile
}

/// Last step of every sign-in path: asks the server who the key belongs to, then stores the key once.
/// Nothing is stored when `/api/v1/me` fails, so a rejected key leaves no trace.
public struct AccountSignIn: Sendable {
    private let me: MeClient
    private let store: any CredentialStore

    public init(client: any HTTPClient, store: any CredentialStore) {
        self.me = MeClient(client: client)
        self.store = store
    }

    public func finish(_ credential: AccountCredential) async throws -> SignedInAccount {
        let profile = try await me.fetch(using: credential)
        let account = Account(
            id: AccountID(rawValue: profile.id), serverURL: credential.serverURL, email: profile.email,
            displayName: profile.name, keyKind: profile.keyKind, scopes: profile.scopes)
        try store.save(credential, for: account.id)
        return SignedInAccount(account: account, profile: profile)
    }
}
