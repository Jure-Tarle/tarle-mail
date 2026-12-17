import Foundation
import TMModel
import TMNetworking

public enum SignOutOutcome: Equatable, Sendable {
    /// Device key revoked on the server; local key deleted.
    case revokedOnServer
    /// The server already rejected the key (401); local key deleted.
    case keyAlreadyInvalid
    /// The server call failed; local key deleted, but the device key stays valid until it is removed
    /// under Settings, Devices in the web app.
    case serverRevokeFailed(HTTPError)
    /// App password: the server has no call for it. Local key deleted; tell the user to revoke it in the web app.
    case revokeAppPasswordInWeb
    /// Nothing stored for the account.
    case noCredential
}

/// Signs an account out: push unregistration hook, server revocation (device keys), then local deletion.
public struct SignOut: Sendable {
    private let client: any HTTPClient
    private let store: any CredentialStore
    private let unregisterPush: @Sendable (AccountCredential) async -> Void

    /// `unregisterPush` is TMPush's job (`DELETE /api/mobile/push`); it runs first, while the key is still valid.
    public init(
        client: any HTTPClient, store: any CredentialStore,
        unregisterPush: @escaping @Sendable (AccountCredential) async -> Void = { _ in }
    ) {
        self.client = client
        self.store = store
        self.unregisterPush = unregisterPush
    }

    /// Local deletion always happens, except when the task is cancelled before it or the store itself fails (thrown).
    public func signOut(account: AccountID) async throws -> SignOutOutcome {
        guard let credential = try store.load(for: account) else { return .noCredential }
        await unregisterPush(credential)

        let outcome: SignOutOutcome
        switch credential.keyKind {
        case .legacy:
            outcome = .revokeAppPasswordInWeb
        case .device:
            let request = HTTPRequest(
                method: .delete, url: credential.serverURL.appending(path: "api/auth/device"),
                headers: ["Accept": "application/json"], credential: credential.bearer)
            do {
                _ = try await client.send(request)
                outcome = .revokedOnServer
            } catch HTTPError.unauthorized {
                outcome = .keyAlreadyInvalid
            } catch let error as HTTPError {
                outcome = .serverRevokeFailed(error)
            }
        }
        try store.delete(for: account)
        return outcome
    }
}
