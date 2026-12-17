import Foundation

/// B6 routes under `/api/v1/drive/**`. Scope `drive`; a key without it, or an account with Drive switched off,
/// gets `APIError.forbidden`. Owner-only actions answer `notFound` or `forbidden` to everyone else (see the doc).
/// Large files go through ``DriveUploader`` and ``download(itemID:to:resumeETag:progress:)``.
public struct DriveAPI: Sendable {
    let client: ServerAPIClient

    private static let drive = ["api", "v1", "drive"]
    private static func item(_ id: String, _ rest: String...) -> [String] { drive + ["items", id] + rest }

    // MARK: Browse

    /// `parent` lists a folder (own or shared) and wins over `view`. `query` searches My Drive by name.
    public func list(
        view: DriveView = .my, parent: String? = nil, query: String? = nil, types: [DriveCategory] = []
    ) async throws -> DriveListing {
        var items = [URLQueryItem(name: "view", value: view.rawValue)]
        if let parent { items.append(URLQueryItem(name: "parent", value: parent)) }
        if let query { items.append(URLQueryItem(name: "q", value: query)) }
        if !types.isEmpty { items.append(URLQueryItem(name: "types", value: types.map(\.rawValue).joined(separator: ","))) }
        return try await client.get(Self.drive + ["items"], query: items)
    }

    /// The user's own folders, flat.
    public func folders() async throws -> [DriveFolder] {
        let envelope: FoldersEnvelope = try await client.get(Self.drive + ["folders"])
        return envelope.folders
    }

    // MARK: Change

    /// In a shared folder the owner is the folder's owner (needs edit). Not retried: a repeat makes a second folder.
    public func createFolder(name: String, parentID: String? = nil) async throws -> DriveEntry {
        let envelope: ItemEnvelope = try await client.send(
            .post, Self.drive + ["items"], body: CreateFolderBody(name: name, parentId: parentID))
        return envelope.item
    }

    public func rename(id: String, to name: String) async throws -> DriveEntry {
        try await update(id, ItemPatch(name: name, trashed: nil))
    }

    public func trash(id: String) async throws -> DriveEntry {
        try await update(id, ItemPatch(name: nil, trashed: true))
    }

    /// Owner only (403 for an editor).
    public func restore(id: String) async throws -> DriveEntry {
        try await update(id, ItemPatch(name: nil, trashed: false))
    }

    /// Owner only, and only from the trash (409 otherwise).
    public func deletePermanently(id: String) async throws {
        _ = try await client.perform(.delete, Self.item(id))
    }

    /// 1 to 200 ids. `trash` is allowed for editors, everything else is owner only. `parentID` is the target of
    /// `move` (nil moves to the top level). Answers how many items changed.
    @discardableResult
    public func bulk(_ action: DriveBulkAction, ids: [String], parentID: String? = nil) async throws -> Int {
        let result: CountEnvelope = try await client.send(
            .post, Self.drive + ["items", "bulk"], body: BulkBody(action: action.rawValue, ids: ids, parentId: parentID),
            idempotent: action != .delete)
        return result.count
    }

    /// Trash, restore or delete email attachments by attachment id (1 to 200). Needs more than read-only access to
    /// the mailbox; `APIError.forbidden` when every attachment was denied.
    @discardableResult
    public func attachments(_ action: DriveAttachmentAction, ids: [String]) async throws -> DriveAttachmentResult {
        try await client.send(
            .post, Self.drive + ["attachments"], body: AttachmentsBody(action: action.rawValue, ids: ids),
            idempotent: action != .delete)
    }

    private func update(_ id: String, _ patch: ItemPatch) async throws -> DriveEntry {
        let envelope: ItemEnvelope = try await client.send(.patch, Self.item(id), body: patch, idempotent: true)
        return envelope.item
    }

    // MARK: Sharing (owner only)

    public func sharing(id: String) async throws -> DriveSharing {
        try await client.get(Self.item(id, "shares"))
    }

    /// `role` defaults to view on the server. 404 for an unknown account, 400 for yourself. Answers the new share list.
    public func addShare(id: String, email: String, role: DriveShareRole = .view) async throws -> [DriveShare] {
        let envelope: SharesEnvelope = try await client.send(
            .post, Self.item(id, "shares"), body: AddShareBody(email: email, role: role))
        return envelope.shares
    }

    public func removeShare(id: String, shareID: String) async throws -> [DriveShare] {
        let response = try await client.perform(
            .delete, Self.item(id, "shares"), query: [URLQueryItem(name: "shareId", value: shareID)])
        let envelope: SharesEnvelope = try client.decode(response)
        return envelope.shares
    }

    /// Turns the public link on or off and answers its token (nil when off). Turning it on again keeps the token;
    /// turning it off kills the old link.
    @discardableResult
    public func setLink(id: String, enabled: Bool) async throws -> String? {
        let result: LinkEnvelope = try await client.send(
            .post, Self.item(id, "link"), body: LinkBody(enabled: enabled), idempotent: true)
        return result.linkToken
    }

    // MARK: Upload (low level; ``DriveUploader`` drives these)

    /// Starts an upload, or continues the open one with the same `name`, `size`, `parentID` and `fingerprint`.
    public func startUpload(
        name: String, size: Int64, contentType: String? = nil, parentID: String? = nil, fingerprint: String? = nil
    ) async throws -> DriveUploadStart {
        try await client.send(
            .post, Self.drive + ["upload"],
            body: StartUploadBody(name: name, size: size, contentType: contentType, parentId: parentID, fingerprint: fingerprint),
            // With a fingerprint a repeat finds the open upload instead of making a second one.
            idempotent: fingerprint != nil)
    }

    /// Sends one part (1-based). Every part but the last must be exactly the session's `partSize`. Re-sending a part
    /// replaces it, so a retry is safe. Answers the part's ETag.
    @discardableResult
    public func uploadPart(uploadID: String, part: Int, data: Data) async throws -> String {
        let response = try await client.perform(
            .put, Self.drive + ["upload", uploadID], query: [URLQueryItem(name: "part", value: String(part))],
            rawBody: data, headers: ["Content-Type": "application/octet-stream"], idempotent: true)
        let result: PartEnvelope = try client.decode(response)
        return result.etag
    }

    /// 409 while parts are missing. Not retried: only the first completion answers with the item.
    public func completeUpload(uploadID: String) async throws -> DriveEntry {
        let response = try await client.perform(.post, Self.drive + ["upload", uploadID], idempotent: false)
        let envelope: ItemEnvelope = try client.decode(response)
        return envelope.item
    }

    public func abortUpload(uploadID: String) async throws {
        _ = try await client.perform(.delete, Self.drive + ["upload", uploadID])
    }
}

// MARK: Envelopes and bodies

private struct FoldersEnvelope: Decodable { let folders: [DriveFolder] }
private struct ItemEnvelope: Decodable { let item: DriveEntry }
private struct SharesEnvelope: Decodable { let shares: [DriveShare] }
private struct CountEnvelope: Decodable { let count: Int }
private struct LinkEnvelope: Decodable { let linkToken: String? }
private struct PartEnvelope: Decodable { let etag: String }

private struct CreateFolderBody: Encodable { let name: String; let parentId: String? }
private struct ItemPatch: Encodable { let name: String?; let trashed: Bool? }
private struct AddShareBody: Encodable { let email: String; let role: DriveShareRole }
private struct LinkBody: Encodable { let enabled: Bool }
private struct AttachmentsBody: Encodable { let action: String; let ids: [String] }

private struct BulkBody: Encodable {
    let action: String
    let ids: [String]
    let parentId: String?
}

private struct StartUploadBody: Encodable {
    let name: String
    let size: Int64
    let contentType: String?
    let parentId: String?
    let fingerprint: String?
}
