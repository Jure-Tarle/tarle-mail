import Foundation
import TMModel

/// B7 routes under `/api/v1/admin/accounts/**` and `/api/v1/admin/mailboxes/**` (docs/native-api-b7.md). They need the
/// admin token for `admin:users` (`ServerAPIClient.init(adminToken:)`, ``AdminTokenStore``): without a live one nothing
/// is sent and ``AdminAccessError/tokenExpiredOrMissing`` is thrown. Failures of the server are ``APIError``:
/// 403 for a missing right (a delegated admin cannot touch admins), 404 for unknown or unreachable ids, 409 for taken
/// addresses, a deleted account or a moved primary mailbox.
public struct AdminUsersAPI: Sendable {
    let client: ServerAPIClient

    private static let accountsPath = ["api", "v1", "admin", "accounts"]
    private static let mailboxesPath = ["api", "v1", "admin", "mailboxes"]

    // MARK: Accounts

    public func accounts() async throws -> AdminAccountList {
        try await client.adminGet(Self.accountsPath)
    }

    /// Creates an account with its primary mailbox (`APIError.conflict` when the address is taken).
    public func createAccount(_ account: AdminAccountCreate) async throws -> ManagedAccount {
        let envelope: AccountEnvelope = try await client.adminSend(.post, Self.accountsPath, body: account)
        return envelope.account
    }

    public func account(id: String) async throws -> ManagedAccountDetail {
        let envelope: AccountDetailEnvelope = try await client.adminGet(Self.accountsPath + [id])
        return envelope.account
    }

    /// Repeating the state is harmless, but a `stepUpToken` is single use, so a lost answer is not retried.
    public func updateAccount(id: String, _ update: AdminAccountUpdate) async throws {
        _ = try await client.adminRequest(.patch, Self.accountsPath + [id], body: update, idempotent: false)
    }

    /// A passkey enrolment link for the account. `stepUpToken` comes from `MeAPI.stepUp` with ``StepUpAction/recoveryLink``
    /// for this account; a missing, used or foreign token is `APIError.unauthorized` (`verification_required`).
    public func recoveryLink(id: String, stepUpToken: String) async throws -> AccountRecoveryLink {
        try await client.adminSend(.post, Self.accountsPath + [id, "recovery"], body: StepUpBody(stepUpToken: stepUpToken))
    }

    public func accountMailboxes(id: String) async throws -> [AccountMailbox] {
        let envelope: AccountMailboxesEnvelope = try await client.adminGet(Self.accountsPath + [id, "mailboxes"])
        return envelope.mailboxes
    }

    /// Soft delete; drive and calendar go to `transferToID`. Not yourself (400), not the primary admin (403), not twice (409).
    /// Returns how many accounts were deleted.
    @discardableResult
    public func deleteAccounts(ids: [String], transferToID: String? = nil) async throws -> Int {
        let result: DeletedAccounts = try await client.adminSend(
            .delete, Self.accountsPath, body: DeleteAccountsBody(ids: ids, transferToId: transferToID), idempotent: false)
        return result.deleted
    }

    /// `APIError.conflict` when the account is not deleted.
    public func restoreAccount(id: String) async throws {
        _ = try await client.adminRequest(.post, Self.accountsPath + [id, "restore"])
    }

    // MARK: Mailboxes

    /// A shared mailbox needs the Team licence (403). A failed routing setup is a 502 and nothing is created.
    public func createMailbox(_ mailbox: AdminMailboxCreate) async throws -> CreatedMailbox {
        try await client.adminSend(.post, Self.mailboxesPath, body: mailbox)
    }

    /// Needs read access (own, a shared grant, or a plain user's mailbox for an admin with user rights).
    public func mailbox(id: String) async throws -> MailboxSettings {
        let envelope: MailboxEnvelope = try await client.adminGet(Self.mailboxesPath + [id])
        return envelope.mailbox
    }

    public func updateMailbox(id: String, _ update: AdminMailboxUpdate) async throws -> MailboxSettings {
        let envelope: MailboxEnvelope = try await client.adminSend(
            .patch, Self.mailboxesPath + [id], body: update, idempotent: true)
        return envelope.mailbox
    }

    /// Removes the routing first (`502` when that fails). Not retried: a repeat after success would be a 404.
    public func deleteMailbox(id: String) async throws {
        _ = try await client.adminRequest(.delete, Self.mailboxesPath + [id], idempotent: false)
    }

    public func storage(mailboxID: String, detail: Bool = false) async throws -> MailboxStorage {
        let query = detail ? [URLQueryItem(name: "detail", value: "1")] : []
        let envelope: StorageEnvelope = try await client.adminGet(Self.mailboxesPath + [mailboxID, "storage"], query: query)
        return envelope.storage
    }

    // MARK: Ownership

    public func ownership(mailboxID: String) async throws -> MailboxOwnership {
        try await client.adminGet(Self.mailboxesPath + [mailboxID, "ownership"])
    }

    /// The primary mailbox of an account is `APIError.conflict`. Repeating it changes nothing.
    public func changeOwnership(mailboxID: String, to change: MailboxOwnerChange) async throws {
        _ = try await client.adminRequest(.post, Self.mailboxesPath + [mailboxID, "ownership"], body: change, idempotent: true)
    }

    // MARK: Sharing

    /// Members and candidates of a shared mailbox the admin owns (404 otherwise).
    public func access(mailboxID: String) async throws -> MailboxAccessList {
        try await client.adminGet(Self.mailboxesPath + [mailboxID, "access"])
    }

    /// Grants or updates one member's permission. Repeating it changes nothing.
    public func grantAccess(mailboxID: String, userID: String, permission: MailboxPermission) async throws {
        _ = try await client.adminRequest(
            .post, Self.mailboxesPath + [mailboxID, "access"], body: GrantBody(userId: userID, permission: permission),
            idempotent: true)
    }

    public func revokeAccess(mailboxID: String, userID: String) async throws {
        _ = try await client.adminRequest(
            .delete, Self.mailboxesPath + [mailboxID, "access"], query: [URLQueryItem(name: "userId", value: userID)])
    }

    // MARK: Aliases

    public func aliases(mailboxID: String) async throws -> MailboxAliasList {
        try await client.adminGet(Self.mailboxesPath + [mailboxID, "aliases"])
    }

    /// Answers the full alias list. `APIError.conflict` for a taken address.
    public func addAlias(mailboxID: String, domainID: String, localPart: String) async throws -> [MailboxAlias] {
        let envelope: AliasesEnvelope = try await client.adminSend(
            .post, Self.mailboxesPath + [mailboxID, "aliases"], body: AliasBody(domainId: domainID, localPart: localPart))
        return envelope.aliases
    }

    /// Answers the full alias list. Not retried: a repeat after success would be a 404.
    public func removeAlias(mailboxID: String, aliasID: String) async throws -> [MailboxAlias] {
        let response = try await client.adminRequest(
            .delete, Self.mailboxesPath + [mailboxID, "aliases"], query: [URLQueryItem(name: "aliasId", value: aliasID)],
            idempotent: false)
        let envelope: AliasesEnvelope = try client.decode(response)
        return envelope.aliases
    }
}

private struct AccountEnvelope: Decodable { let account: ManagedAccount }
private struct AccountDetailEnvelope: Decodable { let account: ManagedAccountDetail }
private struct AccountMailboxesEnvelope: Decodable { let mailboxes: [AccountMailbox] }
private struct MailboxEnvelope: Decodable { let mailbox: MailboxSettings }
private struct StorageEnvelope: Decodable { let storage: MailboxStorage }
private struct AliasesEnvelope: Decodable { let aliases: [MailboxAlias] }
private struct DeletedAccounts: Decodable { let deleted: Int }
private struct StepUpBody: Encodable { let stepUpToken: String }
private struct DeleteAccountsBody: Encodable {
    let ids: [String]
    let transferToId: String?
}
private struct GrantBody: Encodable {
    let userId: String
    let permission: MailboxPermission
}
private struct AliasBody: Encodable {
    let domainId: String
    let localPart: String
}
