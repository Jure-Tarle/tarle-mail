#if DEBUG
import Foundation
import Synchronization
import TMNetworking

/// `POST /api/v1/messages/<message>/attachments/<attachment>/save-to-drive` of the fake server (the macOS fake does the
/// same): the attachment becomes a file at the top of My Files, and saving it twice answers with the same item and
/// `alreadySaved`. An attachment whose id contains `quota` is refused with 413, one whose id contains `gone` (or that is not in the fake mail) with 404, one whose id contains `offline` fails like a lost connection.
final class FakeAttachmentSaves: Sendable {
    private let mail: FakeMailData
    /// The Drive items the route made, by attachment id.
    private let saved = Mutex<[String: Data]>([:])

    init(mail: FakeMailData) {
        self.mail = mail
    }

    func handle(_ request: HTTPRequest, isDeviceKey: Bool, drive: FakeDrive) throws -> HTTPResponse? {
        let parts = request.url.pathComponents.filter { $0 != "/" }
        guard request.method == .post, parts.count == 7, parts[2] == "messages", parts[4] == "attachments", parts[6] == "save-to-drive"
        else { return nil }
        guard isDeviceKey else { return FakeAuthTransport.json(403, ["error": "Forbidden"]) }
        do { try mail.checkOnline() } catch { throw HTTPError.transport(.notConnectedToInternet) }
        let attachmentID = parts[5]
        if attachmentID.contains("offline") { throw HTTPError.transport(.notConnectedToInternet) }
        if let item = saved.withLock({ $0[attachmentID] }) { return Self.answer(item, alreadySaved: true) }
        if attachmentID.contains("quota") { return FakeAuthTransport.json(413, ["error": "Storage quota exceeded"]) }
        if attachmentID.contains("gone") { return FakeAuthTransport.json(404, ["error": "Attachment not found"]) }
        let known = mail.allMessages.flatMap(\.attachments).first { $0.blobId.id == attachmentID }
        guard let known else { return FakeAuthTransport.json(404, ["error": "Attachment not found"]) }
        let upload: [String: Any] = ["name": known.name ?? attachmentID, "size": 0, "contentType": known.type]
        let created = drive.respond(
            HTTPRequest(
                method: .post, url: URL(string: "https://mail.example.com/api/v1/drive/upload")!,
                body: try? JSONSerialization.data(withJSONObject: upload)))
        guard created.status == 200 else { return created }
        saved.withLock { $0[attachmentID] = created.body }
        return Self.answer(created.body, alreadySaved: false)
    }

    /// `{ "item": … }` as the Drive route made it, with `alreadySaved` when the attachment was in Drive before.
    private static func answer(_ item: Data, alreadySaved: Bool) -> HTTPResponse {
        var body = (try? JSONSerialization.jsonObject(with: item)) as? [String: Any] ?? [:]
        if alreadySaved { body["alreadySaved"] = true }
        return FakeAuthTransport.json(200, body)
    }
}
#endif
