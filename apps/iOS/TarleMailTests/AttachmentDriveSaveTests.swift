import Foundation
import Testing
import TMFeatures
import TMModel
import TMNetworking
import TMServerAPI
@testable import TarleMail

private func attachment(_ kind: BlobRef.Kind, _ id: String) -> TMModel.Attachment {
    TMModel.Attachment(blobId: BlobRef(kind: kind, id: id), name: "\(id).pdf", type: "application/pdf", size: 10)
}

@Suite("Save to Drive")
struct AttachmentDriveSaveTests {
    private static let allScopes: Set<String> = ["jmap", "mail:extras", "settings", "contacts", "drive"]

    @Test @MainActor func theMenuShowsForStoredAttachmentsOfAccountsWithDriveAndExtras() {
        let full = AccountFeatures(keyKind: .device, scopes: Self.allScopes, driveEnabled: true)
        #expect(AttachmentDriveSave.canSave(attachment(.attachment, "a1"), features: full))
        // A part of the raw message or an upload is no stored attachment.
        #expect(!AttachmentDriveSave.canSave(attachment(.message, "m1"), features: full))
        #expect(!AttachmentDriveSave.canSave(attachment(.upload, "u1"), features: full))
        let noDrive = AccountFeatures(keyKind: .device, scopes: Self.allScopes.subtracting(["drive"]), driveEnabled: true)
        #expect(!AttachmentDriveSave.canSave(attachment(.attachment, "a1"), features: noDrive))
        let noExtras = AccountFeatures(keyKind: .device, scopes: Self.allScopes.subtracting(["mail:extras"]), driveEnabled: true)
        #expect(!AttachmentDriveSave.canSave(attachment(.attachment, "a1"), features: noExtras))
        #expect(!AttachmentDriveSave.canSave(attachment(.attachment, "a1"), features: .mailOnly))
    }

    @Test func errorsMapToTheFailuresOfTheToast() {
        #expect(DriveSaveFailure(APIError.other(.payloadTooLarge)) == .quota)
        #expect(DriveSaveFailure(APIError.forbidden(message: nil)) == .forbidden)
        #expect(DriveSaveFailure(APIError.unauthorized(message: nil)) == .forbidden)
        #expect(DriveSaveFailure(APIError.notFound(message: nil)) == .notFound)
        #expect(DriveSaveFailure(HTTPError.transport(.notConnectedToInternet)) == .offline)
        #expect(DriveSaveFailure(APIError.other(.client(status: 500, body: Data()))) == .failed)
    }

    @Test @MainActor func theFakeServerSavesOnceAndAnswersAlreadySavedTheSecondTime() async throws {
        let mail = FakeMailData(arguments: ["-uiTesting", "-uiAttachmentMail"])
        let (_, session, _) = try await signedInEnvironment(mail: mail)
        let invoice = try #require(mail.message("e7")?.attachments.first)
        let first = await AttachmentDriveSave.save(invoice, ofMessage: "e7", session: session)
        #expect(first.failure == nil && first.alreadySaved == false)
        #expect(first.item?.name == "invoice-2026-11.pdf")
        let second = await AttachmentDriveSave.save(invoice, ofMessage: "e7", session: session)
        #expect(second.alreadySaved)
        #expect(second.item?.id == first.item?.id)
    }

    @Test @MainActor func quotaMissingAttachmentAndOfflineFail() async throws {
        let mail = FakeMailData(arguments: ["-uiTesting", "-uiAttachmentMail"])
        let (_, session, _) = try await signedInEnvironment(mail: mail)
        let files = try #require(mail.message("e7")?.attachments)
        let quota = await AttachmentDriveSave.save(files[1], ofMessage: "e7", session: session)
        #expect(quota.failure == .quota && quota.item == nil)
        let gone = await AttachmentDriveSave.save(files[2], ofMessage: "e7", session: session)
        #expect(gone.failure == .notFound)
        mail.setOffline(true)
        let offline = await AttachmentDriveSave.save(files[0], ofMessage: "e7", session: session)
        #expect(offline.failure == .offline)
    }

    @Test @MainActor func theToastOffersShowInDriveOnlyAfterASave() throws {
        let item = try JSONDecoder.iso8601Fixture.decode(
            SavedDriveItem.self,
            from: Data(
                """
                {"id":"d-1","kind":"file","name":"a.pdf","parentId":null,"ownerId":"u","role":"owner","updatedAt":"2026-11-24T10:00:00Z"}
                """.utf8))
        var shown: String?
        let saved = AttachmentDriveSave.toast(for: DriveSaveResult(item: item), name: "a.pdf") { shown = $0 }
        #expect(saved.message == "“a.pdf” saved to Drive." && saved.actionTitle != nil)
        saved.action?()
        #expect(shown == "d-1")
        let again = AttachmentDriveSave.toast(for: DriveSaveResult(item: item, alreadySaved: true), name: "a.pdf") { _ in }
        #expect(again.message == "“a.pdf” is already in Drive.")
        let failed = AttachmentDriveSave.toast(for: DriveSaveResult(failure: .quota), name: "a.pdf") { _ in }
        #expect(failed.actionTitle == nil && failed.message == DriveSaveFailure.quota.message)
    }
}

private extension JSONDecoder {
    static var iso8601Fixture: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
