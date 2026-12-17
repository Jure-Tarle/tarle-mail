import Foundation

/// B5 routes under `/api/v1/contacts/**`. Scope `contacts`. Contacts belong to the mailbox owner and are
/// addressed by `mailboxID` plus the contact's address. Reading needs read access to the mailbox, every change
/// needs manage access; anything else is `APIError.notFound` ("Mailbox not found").
public struct ContactsAPI: Sendable {
    let client: ServerAPIClient

    private static let path = ["api", "v1", "contacts"]

    /// Alphabetical, substring match on name or address. The server's `limit` defaults to 200 and is capped at 500.
    public func list(mailboxID: String, query: String? = nil, limit: Int? = nil) async throws -> [Contact] {
        var items = [URLQueryItem(name: "mailboxId", value: mailboxID)]
        if let query { items.append(URLQueryItem(name: "q", value: query)) }
        if let limit { items.append(URLQueryItem(name: "limit", value: String(limit))) }
        let envelope: ContactsEnvelope = try await client.get(Self.path, query: items)
        return envelope.contacts
    }

    /// One contact. An address that is not stored gives an empty card (`source == nil`).
    public func contact(mailboxID: String, address: String) async throws -> Contact {
        let envelope: ContactEnvelope = try await client.get(Self.path, query: Self.key(mailboxID, address))
        return envelope.contact
    }

    /// Creates a manual contact or renames the stored one (name at most 100 characters). Repeating it changes nothing.
    public func create(mailboxID: String, address: String, displayName: String? = nil) async throws -> Contact {
        let envelope: ContactEnvelope = try await client.send(
            .post, Self.path, body: ContactBody(mailboxId: mailboxID, address: address, displayName: displayName),
            idempotent: true)
        return envelope.contact
    }

    /// The name is required. 403 for the address of another user's own account.
    public func update(mailboxID: String, address: String, displayName: String) async throws -> Contact {
        let envelope: ContactEnvelope = try await client.send(
            .patch, Self.path, body: ContactBody(mailboxId: mailboxID, address: address, displayName: displayName),
            idempotent: true)
        return envelope.contact
    }

    /// Removes the contact and its stored avatar.
    public func delete(mailboxID: String, address: String) async throws {
        _ = try await client.perform(.delete, Self.path, query: Self.key(mailboxID, address))
    }

    /// Recipient autocomplete: the address, the name or any word of the name starts with `query`.
    /// `limit` defaults to 20 on the server and is capped at 50. Blocked contacts come back with `blocked`.
    public func search(query: String, mailboxID: String, limit: Int? = nil) async throws -> [Contact] {
        var items = [URLQueryItem(name: "mailboxId", value: mailboxID), URLQueryItem(name: "q", value: query)]
        if let limit { items.append(URLQueryItem(name: "limit", value: String(limit))) }
        let envelope: ContactsEnvelope = try await client.get(Self.path + ["search"], query: items)
        return envelope.contacts
    }

    /// Flags the contact blocked and adds the mailbox's rule that sends its mail to Trash. Repeating it changes nothing.
    @discardableResult
    public func block(mailboxID: String, address: String) async throws -> Contact {
        let envelope: ContactEnvelope = try await client.send(
            .post, Self.path + ["block"], body: ContactBody(mailboxId: mailboxID, address: address, displayName: nil),
            idempotent: true)
        return envelope.contact
    }

    /// Removes the mailbox's block rule; the contact stays blocked while another mailbox still blocks the address.
    @discardableResult
    public func unblock(mailboxID: String, address: String) async throws -> Contact {
        let response = try await client.perform(.delete, Self.path + ["block"], query: Self.key(mailboxID, address))
        let envelope: ContactEnvelope = try client.decode(response)
        return envelope.contact
    }

    /// The avatar image bytes (`preview` asks for the small one), or nil when the contact has none.
    public func avatar(mailboxID: String, address: String, preview: Bool = false) async throws -> Data? {
        var items = Self.key(mailboxID, address)
        if preview { items.append(URLQueryItem(name: "variant", value: "preview")) }
        do {
            return try await client.perform(.get, Self.path + ["avatar"], query: items).body
        } catch APIError.notFound {
            return nil
        }
    }

    private static func key(_ mailboxID: String, _ address: String) -> [URLQueryItem] {
        [URLQueryItem(name: "mailboxId", value: mailboxID), URLQueryItem(name: "address", value: address)]
    }
}

private struct ContactsEnvelope: Decodable { let contacts: [Contact] }
private struct ContactEnvelope: Decodable { let contact: Contact }

private struct ContactBody: Encodable {
    let mailboxId: String
    let address: String
    let displayName: String?
}
