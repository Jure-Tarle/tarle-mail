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
}
