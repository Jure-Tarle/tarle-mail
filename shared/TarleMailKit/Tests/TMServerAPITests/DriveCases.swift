import Foundation
import Testing
import TMModel
@testable import TMServerAPI

// Samples come from docs/native-api-b6.md and src/lib/drive/*.ts of the web repo (branch native-api-b6).

private let drivePath = "/api/v1/drive"

private let fileJSON = #"""
{"id":"drv_1","kind":"file","name":"Report.pdf","size":2048,"contentType":"application/pdf","parentId":"drv_f","ownerId":"usr_1",
 "ownerName":"Anna","ownerHasAvatar":true,"role":"owner","shared":true,"linkToken":"tok123","trashedAt":null,
 "updatedAt":"2026-11-02T10:00:00.000Z"}
"""#

private let folderJSON = #"""
{"id":"drv_f","kind":"folder","name":"Taxes","size":0,"contentType":"application/octet-stream","parentId":null,"ownerId":"usr_1",
 "ownerName":"Anna","ownerHasAvatar":false,"role":"edit","shared":false,"linkToken":null,"trashedAt":"2026-11-03T10:00:00.000Z",
 "updatedAt":"2026-11-02T10:00:00.000Z"}
"""#

private let attachmentJSON = #"""
{"id":"att_1","kind":"file","name":"scan.png","size":99,"contentType":"image/png","parentId":null,"ownerId":"usr_1",
 "ownerName":"Anna","ownerHasAvatar":false,"role":"view","shared":false,"linkToken":null,"trashedAt":null,
 "updatedAt":"2026-11-02T10:00:00Z","source":{"messageId":"msg_1","subject":"Scan","direction":"inbound","canDelete":true}}
"""#

private func expectFile(_ item: DriveEntry) {
    #expect(item.id == "drv_1" && item.kind == .file && item.name == "Report.pdf" && item.size == 2048)
    #expect(item.contentType == "application/pdf" && item.parentId == "drv_f" && item.ownerName == "Anna")
    #expect(item.role == .owner && item.shared && item.linkToken == "tok123" && item.trashedAt == nil && item.source == nil)
    #expect(item.updatedAt == date("2026-11-02T10:00:00.000Z"))
}

let driveCases: [APICase] = [
    APICase(
        name: "drive.list", method: "GET", path: "\(drivePath)/items",
        query: ["view": "my", "parent": "drv_f", "q": "rep", "types": "photos,documents"],
        response: #"""
        {"items":[\#(fileJSON),\#(folderJSON),\#(attachmentJSON)],"path":[{"id":"drv_f","name":"Taxes"}],"role":"edit",
         "storageUsed":5000,"storageLimit":10737418240}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let listing = try await client.drive.list(view: .my, parent: "drv_f", query: "rep", types: [.photos, .documents])
            #expect(listing.items.count == 3 && listing.path == [DriveCrumb(id: "drv_f", name: "Taxes")])
            #expect(listing.role == .edit && listing.storageUsed == 5000 && listing.storageLimit == 10_737_418_240)
            expectFile(listing.items[0])
            #expect(listing.items[1].kind == .folder && listing.items[1].role == .edit && listing.items[1].trashedAt == date("2026-11-03T10:00:00.000Z"))
            #expect(listing.items[2].source == DriveEntry.Source(messageId: "msg_1", subject: "Scan", direction: .inbound, canDelete: true))
        }),
    APICase(
        name: "drive.list.trashWithoutLimit", method: "GET", path: "\(drivePath)/items", query: ["view": "trash"],
        response: #"{"items":[],"path":[],"role":"owner","storageUsed":0,"storageLimit":null}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let listing = try await client.drive.list(view: .trash)
            #expect(listing.items.isEmpty && listing.storageLimit == nil && listing.role == .owner)
        }),
    APICase(
        name: "drive.folders", method: "GET", path: "\(drivePath)/folders",
        response: #"{"folders":[{"id":"drv_f","name":"Taxes","parentId":null},{"id":"drv_g","name":"2026","parentId":"drv_f"}]}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let folders = try await client.drive.folders()
            #expect(folders == [DriveFolder(id: "drv_f", name: "Taxes", parentId: nil), DriveFolder(id: "drv_g", name: "2026", parentId: "drv_f")])
        }),
    APICase(
        name: "drive.createFolder", method: "POST", path: "\(drivePath)/items", body: #"{"name":"Taxes","parentId":"drv_p"}"#,
        response: #"{"item":\#(folderJSON)}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let folder = try await client.drive.createFolder(name: "Taxes", parentID: "drv_p")
            #expect(folder.id == "drv_f" && folder.kind == .folder)
        }),
    APICase(
        name: "drive.rename", method: "PATCH", path: "\(drivePath)/items/drv_1", body: #"{"name":"Report 2026.pdf"}"#,
        response: #"{"item":\#(fileJSON)}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            expectFile(try await client.drive.rename(id: "drv_1", to: "Report 2026.pdf"))
        }),
    APICase(
        name: "drive.trash", method: "PATCH", path: "\(drivePath)/items/drv_1", body: #"{"trashed":true}"#,
        response: #"{"item":\#(fileJSON)}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            _ = try await client.drive.trash(id: "drv_1")
        }),
    APICase(
        name: "drive.restore", method: "PATCH", path: "\(drivePath)/items/drv_1", body: #"{"trashed":false}"#,
        response: #"{"item":\#(fileJSON)}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            _ = try await client.drive.restore(id: "drv_1")
        }),
    APICase(
        name: "drive.deletePermanently", method: "DELETE", path: "\(drivePath)/items/drv_1", idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            try await client.drive.deletePermanently(id: "drv_1")
        }),
    APICase(
        name: "drive.bulk.move", method: "POST", path: "\(drivePath)/items/bulk",
        body: #"{"action":"move","ids":["a","b"],"parentId":"drv_f"}"#, response: #"{"count":2}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.drive.bulk(.move, ids: ["a", "b"], parentID: "drv_f") == 2)
        }),
    APICase(
        name: "drive.bulk.trash", method: "POST", path: "\(drivePath)/items/bulk", body: #"{"action":"trash","ids":["a"]}"#,
        response: #"{"count":1}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.drive.bulk(.trash, ids: ["a"]) == 1)
        }),
    APICase(
        name: "drive.bulk.delete", method: "POST", path: "\(drivePath)/items/bulk", body: #"{"action":"delete","ids":["a"]}"#,
        response: #"{"count":1}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.drive.bulk(.delete, ids: ["a"]) == 1)
        }),
    APICase(
        name: "drive.shares.get", method: "GET", path: "\(drivePath)/items/drv_1/shares",
        response: #"{"shares":[{"id":"shr_1","userId":"usr_2","name":"Ben","email":"ben@example.com","role":"edit"}],"linkToken":null}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let sharing = try await client.drive.sharing(id: "drv_1")
            #expect(sharing.shares == [DriveShare(id: "shr_1", userId: "usr_2", name: "Ben", email: "ben@example.com", role: .edit)])
            #expect(sharing.linkToken == nil)
        }),
    APICase(
        name: "drive.shares.add", method: "POST", path: "\(drivePath)/items/drv_1/shares",
        body: #"{"email":"ben@example.com","role":"view"}"#,
        response: #"{"shares":[{"id":"shr_1","userId":"usr_2","name":"Ben","email":"ben@example.com","role":"view"}]}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let shares = try await client.drive.addShare(id: "drv_1", email: "ben@example.com")
            #expect(shares.first?.role == .view)
        }),
    APICase(
        name: "drive.shares.remove", method: "DELETE", path: "\(drivePath)/items/drv_1/shares", query: ["shareId": "shr_1"],
        response: #"{"shares":[]}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.drive.removeShare(id: "drv_1", shareID: "shr_1").isEmpty)
        }),
    APICase(
        name: "drive.link.on", method: "POST", path: "\(drivePath)/items/drv_1/link", body: #"{"enabled":true}"#,
        response: #"{"linkToken":"tok123"}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.drive.setLink(id: "drv_1", enabled: true) == "tok123")
        }),
    APICase(
        name: "drive.link.off", method: "POST", path: "\(drivePath)/items/drv_1/link", body: #"{"enabled":false}"#,
        response: #"{"linkToken":null}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.drive.setLink(id: "drv_1", enabled: false) == nil)
        }),
    APICase(
        name: "drive.attachments.trash", method: "POST", path: "\(drivePath)/attachments",
        body: #"{"action":"trash","ids":["att_1","att_2"]}"#, response: #"{"count":1,"denied":1}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.drive.attachments(.trash, ids: ["att_1", "att_2"]) == DriveAttachmentResult(count: 1, denied: 1))
        }),
    APICase(
        name: "drive.attachments.delete", method: "POST", path: "\(drivePath)/attachments",
        body: #"{"action":"delete","ids":["att_1"]}"#, response: #"{"count":1,"denied":0}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.drive.attachments(.delete, ids: ["att_1"]).count == 1)
        }),
    APICase(
        name: "drive.upload.start", method: "POST", path: "\(drivePath)/upload",
        body: #"{"name":"big.bin","size":150000000,"contentType":"application/zip","parentId":"drv_f","fingerprint":"abc"}"#,
        response: #"{"id":"upl_1","partSize":67108864,"parts":3,"uploaded":[1,2],"resumed":true}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let start = try await client.drive.startUpload(
                name: "big.bin", size: 150_000_000, contentType: "application/zip", parentID: "drv_f", fingerprint: "abc")
            guard case .open(let session) = start else { Issue.record("expected an open upload"); return }
            #expect(session == DriveUploadSession(id: "upl_1", partSize: 67_108_864, parts: 3, uploaded: [1, 2], resumed: true))
        }),
    APICase(
        name: "drive.upload.start.fresh", method: "POST", path: "\(drivePath)/upload", body: #"{"name":"a.txt","size":10}"#,
        response: #"{"id":"upl_2","partSize":67108864,"parts":1,"uploaded":[]}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            guard case .open(let session) = try await client.drive.startUpload(name: "a.txt", size: 10) else {
                Issue.record("expected an open upload")
                return
            }
            #expect(session.uploaded.isEmpty && !session.resumed && session.parts == 1)
        }),
    APICase(
        name: "drive.upload.start.empty", method: "POST", path: "\(drivePath)/upload", body: #"{"name":"empty.txt","size":0}"#,
        response: #"{"item":\#(fileJSON),"complete":true}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            guard case .complete(let item) = try await client.drive.startUpload(name: "empty.txt", size: 0) else {
                Issue.record("expected the stored item")
                return
            }
            expectFile(item)
        }),
    APICase(
        name: "drive.upload.complete", method: "POST", path: "\(drivePath)/upload/upl_1", response: #"{"item":\#(fileJSON)}"#,
        idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            expectFile(try await client.drive.completeUpload(uploadID: "upl_1"))
        }),
    APICase(
        name: "drive.upload.abort", method: "DELETE", path: "\(drivePath)/upload/upl_1", idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            try await client.drive.abortUpload(uploadID: "upl_1")
        }),
]
