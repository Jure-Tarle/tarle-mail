import Foundation
import TMJMAP
import TMModel

/// The JMAP reads and uploads the feature models need beyond what `MailService` (sync and outbox) offers. The live
/// implementation uses `JMAPClient`; tests use an in-memory one.
public protocol MailBackend: Sendable {
    /// `Email/get` with headers and text and HTML body values. Throws ``LoadFailure/notFound`` for an unknown id.
    func detail(emailId: String) async throws -> EmailDetail

    /// `Email/query` (newest first) followed by `Email/get`, for the server half of a search.
    func search(filter: EmailFilter, limit: Int) async throws -> [EmailSummary]

    /// Uploads an attachment as a blob (`JMAPError.uploadTooLarge` above the server's limit).
    func upload(_ data: Data, type: String, name: String) async throws -> BlobRef

    /// Downloads a blob (an attachment or an inline part) into `destination`, streamed to disk, replacing a file that
    /// is there. `name` and `type` only shape the download URL.
    func downloadAttachment(blobId: BlobRef, name: String, type: String, to destination: URL) async throws

    /// `Mailbox/set` create of a user folder with the full `name` (`Projects/2024` nests) in the Tarle Mail mailbox
    /// `mailboxId`. Returns the id of the new folder.
    func createFolder(name: String, in mailboxId: String) async throws -> String

    /// `Mailbox/set` update of the names of user folders, keyed by folder id, in one call.
    func renameFolders(_ names: [String: String]) async throws

    /// `Mailbox/set` destroy of a user folder; mail still in it moves to Trash.
    func deleteFolder(id: String) async throws
}

/// Backends that do not offer a call (the UI test environments) answer with a failure instead of crashing.
extension MailBackend {
    public func downloadAttachment(blobId: BlobRef, name: String, type: String, to destination: URL) async throws {
        throw LoadFailure.failed(String(localized: "Attachments are not available for this account."))
    }

    public func createFolder(name: String, in mailboxId: String) async throws -> String {
        throw LoadFailure.failed(String(localized: "Folders cannot be managed for this account."))
    }

    public func renameFolders(_ names: [String: String]) async throws {
        throw LoadFailure.failed(String(localized: "Folders cannot be managed for this account."))
    }

    public func deleteFolder(id: String) async throws {
        throw LoadFailure.failed(String(localized: "Folders cannot be managed for this account."))
    }
}

public struct JMAPMailBackend: MailBackend {
    public let client: JMAPClient

    public init(client: JMAPClient) {
        self.client = client
    }

    public func detail(emailId: String) async throws -> EmailDetail {
        let response = try await client.call(
            EmailGet(
                ids: .list([emailId]),
                properties: EmailProperties.detail, fetchTextBodyValues: true, fetchHTMLBodyValues: true))
        guard let email = response.list.first else { throw LoadFailure.notFound }
        return try email.detail()
    }

    public func search(filter: EmailFilter, limit: Int) async throws -> [EmailSummary] {
        let found = try await client.call(EmailQuery(filter: filter, sort: [.receivedAt()], limit: limit))
        guard !found.ids.isEmpty else { return [] }
        let response = try await client.call(EmailGet(ids: .list(found.ids)))
        let byId = Dictionary(response.list.compactMap { email in try? email.summary() }.map { ($0.id, $0) }) { first, _ in first }
        return found.ids.compactMap { byId[$0] }
    }

    public func upload(_ data: Data, type: String, name: String) async throws -> BlobRef {
        try await client.upload(data, type: type, name: name).blobId
    }

    public func downloadAttachment(blobId: BlobRef, name: String, type: String, to destination: URL) async throws {
        try await client.download(blob: blobId, name: name, type: type, to: destination)
    }

    public func createFolder(name: String, in mailboxId: String) async throws -> String {
        let key = "folder"
        let result = try await client.call(
            MailboxSet(create: [key: MailboxCreate(name: name, parentId: .account(mailboxId: mailboxId))]))
        if let rejection = result.notCreated[key] { throw Self.failure(rejection) }
        guard let id = result.created[key]?.id else {
            throw JMAPError.malformedResponse("Mailbox/set did not report the created folder")
        }
        return id
    }

    public func renameFolders(_ names: [String: String]) async throws {
        guard !names.isEmpty else { return }
        let result = try await client.call(MailboxSet(rename: names))
        if let rejection = result.notUpdated.values.first { throw Self.failure(rejection) }
    }

    public func deleteFolder(id: String) async throws {
        let result = try await client.call(MailboxSet(destroy: [id], onDestroyRemoveEmails: true))
        if let rejection = result.notDestroyed[id] { throw Self.failure(rejection) }
    }

    /// A rejected object: the server's own words, except for the two cases the UI has states for.
    private static func failure(_ error: JMAPSetError) -> LoadFailure {
        switch error.type {
        case "forbidden": .forbidden
        case "notFound": .notFound
        default: .failed(error.description ?? error.type)
        }
    }
}
