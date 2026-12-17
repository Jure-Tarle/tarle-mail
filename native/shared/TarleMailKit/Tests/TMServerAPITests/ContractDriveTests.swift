import Foundation
import TMNetworking
import TMServerAPI
import Testing

// Drive (`drive`): browsing, folders, trash, sharing, the public link and the multipart upload, against the Drive fixtures of
// `drive@native.test`. The account list answers 403 for an account with Drive switched off.

@Suite("Contract.drive", .tags(.contract), .serialized, .enabled(if: ContractEnvironment.isConfigured, ContractEnvironment.skipMessage))
struct ContractDriveTests {
    private let environment: ContractEnvironment
    private let api: DriveAPI

    init() async throws {
        environment = try ContractEnvironment.required()
        api = try await ContractSession.shared.client(.drive).drive
    }

    private func item(named name: String, in listing: DriveListing) throws -> DriveEntry {
        try #require(listing.items.first { $0.name == name }, "\(name) in \(listing.items.map(\.name))")
    }

    private func tempFile(bytes: Int64, fill: UInt8 = 0x41) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "contract-\(UUID().uuidString).bin")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        if fill == 0 {
            try handle.truncate(atOffset: UInt64(bytes))  // sparse: no disk or memory for the zeros
        } else {
            try handle.write(contentsOf: Data(repeating: fill, count: Int(bytes)))
        }
        return url
    }

    // MARK: Browse

    @Test func myDriveHoldsTheFixtureTree() async throws {
        let root = try await api.list()
        let documents = try item(named: "Documents", in: root)
        #expect(documents.kind == .folder && documents.role == .owner)
        _ = try item(named: "Photos", in: root)
        _ = try item(named: "public-note.txt", in: root)

        let inDocuments = try await api.list(parent: documents.id)
        #expect(inDocuments.path.map(\.name).last == "Documents")
        let big = try item(named: "big-file.bin", in: inDocuments)
        #expect(big.id == (try environment.value("TM_DRIVE_BIG_FILE_ID")) && big.size == 68_157_440)
        _ = try item(named: "readme.txt", in: inDocuments)
        let reports = try item(named: "Reports", in: inDocuments)
        #expect(try item(named: "report.pdf", in: try await api.list(parent: reports.id)).kind == .file)

        let found = try await api.list(query: "readme")
        #expect(found.items.map(\.name) == ["readme.txt"])
        let folders = try await api.folders()
        #expect(Set(folders.map(\.name)).isSuperset(of: ["Documents", "Reports", "Photos"]))
    }

    @Test func theTrashHoldsTheTrashedFixtureAndSharedWithMeHoldsTheShares() async throws {
        #expect(try await api.list(view: .trash).items.contains { $0.name == "trashed.txt" })
        let sharedWithUser = try await ContractSession.shared.client(.user).drive.list(view: .shared)
        let folder = try item(named: "Shared with user (view)", in: sharedWithUser)
        #expect(folder.role == .view && folder.shared)
        let inside = try await ContractSession.shared.client(.user).drive.list(parent: folder.id)
        #expect(inside.role == .view && inside.items.contains { $0.name == "shared-note.txt" })
    }

    // MARK: Change

    @Test func aFolderIsCreatedRenamedTrashedRestoredAndDeleted() async throws {
        let name = uniqueName("folder")
        let folder = try await api.createFolder(name: name)
        #expect(folder.kind == .folder && folder.name == name && folder.parentId == nil)
        let renamed = try await api.rename(id: folder.id, to: name + "-renamed")
        #expect(renamed.name == name + "-renamed")
        #expect(try await api.trash(id: folder.id).trashedAt != nil)
        #expect(try await api.list(view: .trash).items.contains { $0.id == folder.id })
        #expect(try await api.restore(id: folder.id).trashedAt == nil)
        let notTrashed = await #expect(throws: APIError.self) { try await api.deletePermanently(id: folder.id) }
        #expect(notTrashed.isConflict, "delete outside the trash: \(String(describing: notTrashed))")
        _ = try await api.trash(id: folder.id)
        try await api.deletePermanently(id: folder.id)
        #expect(try await api.list(view: .trash).items.contains { $0.id == folder.id } == false)
    }

    @Test func bulkActionsMoveAndTrashSeveralItems() async throws {
        let parent = try await api.createFolder(name: uniqueName("bulk-parent"))
        let first = try await api.createFolder(name: uniqueName("bulk"))
        let second = try await api.createFolder(name: uniqueName("bulk"))
        #expect(try await api.bulk(.move, ids: [first.id, second.id], parentID: parent.id) == 2)
        #expect(try await api.list(parent: parent.id).items.count == 2)
        #expect(try await api.bulk(.trash, ids: [parent.id]) == 1)
        #expect(try await api.bulk(.delete, ids: [parent.id]) == 1)
    }

    @Test func aFolderCannotMoveIntoItself() async throws {
        let folder = try await api.createFolder(name: uniqueName("self"))
        let error = await #expect(throws: APIError.self) { _ = try await api.bulk(.move, ids: [folder.id], parentID: folder.id) }
        #expect(error.isBadRequest)
        _ = try await api.bulk(.trash, ids: [folder.id])
        _ = try await api.bulk(.delete, ids: [folder.id])
    }

    // MARK: Sharing

    @Test func sharingAndThePublicLinkOfAFixtureFolderAndOfANewOne() async throws {
        let publicItem = try environment.value("TM_DRIVE_PUBLIC_ITEM_ID")
        let sharing = try await api.sharing(id: publicItem)
        #expect(sharing.linkToken == (try environment.value("TM_DRIVE_PUBLIC_TOKEN")))

        let folder = try await api.createFolder(name: uniqueName("shared"))
        let shares = try await api.addShare(id: folder.id, email: try environment.value("TM_USER_EMAIL"), role: .edit)
        let share = try #require(shares.first { $0.email == (try? environment.value("TM_USER_EMAIL")) })
        #expect(share.role == .edit)
        let asUser = try await ContractSession.shared.client(.user).drive
        #expect(try await asUser.list(view: .shared).items.contains { $0.id == folder.id })
        #expect(try await api.removeShare(id: folder.id, shareID: share.id).isEmpty)

        let token = try #require(try await api.setLink(id: folder.id, enabled: true))
        #expect(!token.isEmpty && token.count >= 20)
        #expect(try await api.setLink(id: folder.id, enabled: true) == token)
        #expect(try await api.setLink(id: folder.id, enabled: false) == nil)
        _ = try await api.trash(id: folder.id)
        try await api.deletePermanently(id: folder.id)
    }

    @Test func sharingErrorsAreReportedByTheirStatus() async throws {
        let folder = try await api.createFolder(name: uniqueName("share-errors"))
        let unknown = await #expect(throws: APIError.self) { _ = try await api.addShare(id: folder.id, email: "nobody@native.test") }
        #expect(unknown.isNotFound)
        let yourself = await #expect(throws: APIError.self) {
            _ = try await api.addShare(id: folder.id, email: try environment.value("TM_DRIVE_EMAIL"))
        }
        #expect(yourself.isBadRequest)
        // A view-only share is not the owner: the owner-only routes answer 404.
        let asUser = try await ContractSession.shared.client(.user).drive
        let sharedFolder = try item(named: "Shared with user (view)", in: try await asUser.list(view: .shared))
        let viewer = await #expect(throws: APIError.self) { _ = try await asUser.sharing(id: sharedFolder.id) }
        #expect(viewer.isNotFound)
        _ = try await api.trash(id: folder.id)
        try await api.deletePermanently(id: folder.id)
    }

    // MARK: Upload

    @Test func aSmallFileUploadsInOnePartAndDownloadsAgain() async throws {
        let source = try tempFile(bytes: 300_000, fill: 0x5a)
        let destination = FileManager.default.temporaryDirectory.appending(path: "contract-\(UUID().uuidString).out")
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: destination)
        }
        let name = uniqueName("small") + ".bin"
        let uploader = DriveUploader(api: api, fileURL: source, name: name, contentType: "application/octet-stream")
        let stored = try await uploader.upload()
        #expect(stored.name == name && stored.size == 300_000 && stored.kind == .file)
        let result = try await api.download(itemID: stored.id, to: destination)
        #expect(result.bytes == 300_000)
        #expect(try Data(contentsOf: destination) == Data(repeating: 0x5a, count: 300_000))
        _ = try await api.trash(id: stored.id)
        try await api.deletePermanently(id: stored.id)
    }

    /// 64 MiB + 1 MiB: two parts of the server's real part size, like the `big-file.bin` fixture.
    @Test(.timeLimit(.minutes(5))) func aFileOverThePartSizeUploadsInTwoPartsAndResumesByFingerprint() async throws {
        let size: Int64 = 65 * 1_048_576
        let source = try tempFile(bytes: size, fill: 0)
        defer { try? FileManager.default.removeItem(at: source) }
        let name = uniqueName("two-parts") + ".bin"
        let fingerprint = try DriveUploader.fingerprint(of: source, name: name)

        // Start by hand: one part is sent, then a second start with the same fingerprint resumes the open upload.
        guard case .open(let session) = try await api.startUpload(name: name, size: size, fingerprint: fingerprint) else {
            Issue.record("a 65 MiB file must open an upload")
            return
        }
        #expect(session.parts == 2 && session.partSize == 64 * 1_048_576 && session.uploaded.isEmpty && !session.resumed)
        let firstPart = Data(count: session.partSize)
        let etag = try await api.uploadPart(uploadID: session.id, part: 1, data: firstPart)
        #expect(!etag.isEmpty)
        guard case .open(let resumed) = try await api.startUpload(name: name, size: size, fingerprint: fingerprint) else {
            Issue.record("the open upload must be found again")
            return
        }
        #expect(resumed.id == session.id && resumed.resumed && resumed.uploaded == [1])

        // Completing with a part missing is a conflict; a part of the wrong length is a bad request.
        let incomplete = await #expect(throws: APIError.self) { _ = try await api.completeUpload(uploadID: session.id) }
        #expect(incomplete.isConflict, "complete with a missing part: \(String(describing: incomplete))")
        let wrongLength = await #expect(throws: APIError.self) { _ = try await api.uploadPart(uploadID: session.id, part: 2, data: Data(count: 10)) }
        #expect(wrongLength.isBadRequest)

        // The uploader continues from the resumed state and finishes.
        let uploader = DriveUploader(api: api, fileURL: source, name: name)
        let stored = try await uploader.upload()
        #expect(stored.size == size && stored.name == name)

        let destination = FileManager.default.temporaryDirectory.appending(path: "contract-\(UUID().uuidString).out")
        defer { try? FileManager.default.removeItem(at: destination) }
        let downloaded = try await api.download(itemID: stored.id, to: destination)
        #expect(downloaded.bytes == size)
        #expect(try FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int64 == size)

        _ = try await api.trash(id: stored.id)
        try await api.deletePermanently(id: stored.id)
    }

    @Test func anUploadCanBeAbortedAndAnEmptyFileIsStoredAtOnce() async throws {
        let name = uniqueName("aborted") + ".bin"
        guard case .open(let session) = try await api.startUpload(name: name, size: 1_000) else {
            Issue.record("a file with content must open an upload")
            return
        }
        try await api.abortUpload(uploadID: session.id)
        let gone = await #expect(throws: APIError.self) { _ = try await api.completeUpload(uploadID: session.id) }
        #expect(gone.isNotFound)

        guard case .complete(let empty) = try await api.startUpload(name: uniqueName("empty") + ".txt", size: 0) else {
            Issue.record("an empty file is stored at once")
            return
        }
        #expect(empty.size == 0)
        _ = try await api.trash(id: empty.id)
        try await api.deletePermanently(id: empty.id)
    }

    @Test func tooLargeAFileIsRefusedBeforeAnythingIsSent() async throws {
        let error = await #expect(throws: APIError.self) { _ = try await api.startUpload(name: "huge.bin", size: 700 * 1_073_741_824) }
        guard case .other(.payloadTooLarge)? = error else { Issue.record("expected 413, got \(String(describing: error))"); return }
    }

    // MARK: Validation, 401, 403

    @Test func invalidInputIsABadRequestOrNotFound() async throws {
        let blank = await #expect(throws: APIError.self) { _ = try await api.createFolder(name: "   ") }
        #expect(blank.isBadRequest)
        let none = await #expect(throws: APIError.self) { _ = try await api.bulk(.trash, ids: []) }
        #expect(none.isBadRequest)
        let unknown = await #expect(throws: APIError.self) { _ = try await api.rename(id: "nfx-does-not-exist", to: "x") }
        #expect(unknown.isNotFound)
        let parent = await #expect(throws: APIError.self) { _ = try await api.createFolder(name: "x", parentID: "nfx-does-not-exist") }
        #expect(parent.isNotFound)
    }

    @Test func driveWithAnUnknownKeyIsUnauthorized() async throws {
        try await expectUnauthorized { try await $0.drive.list() }
        try await expectUnauthorized { try await $0.drive.createFolder(name: "x") }
        try await expectUnauthorized { try await $0.drive.startUpload(name: "x", size: 1) }
    }

    @Test func driveWithoutTheScopeOrWithDriveOffIsForbidden() async throws {
        try await expectForbidden { try await $0.drive.list() }
        try await expectForbidden { try await $0.drive.folders() }
        try await expectForbidden { try await $0.drive.createFolder(name: "x") }
        // An account with Drive off never gets the scope, even when the app asks for it.
        let noDrive = try await ContractSession.shared.client(.noDrive).drive
        await #expect(throws: APIError.forbidden(message: "Forbidden")) { _ = try await noDrive.list() }
    }
}
