import Foundation
import Testing
import TMFeatures
import TMModel
import TMServerAPI
@testable import TarleMail

/// "Save to Drive" for the attachments of the open message, on the fake server (plans/01 M3.3): when the commands are
/// available, what the request does, and what the notice says.
@MainActor
@Suite("Save attachments to Drive")
struct AttachmentDriveTests {
    private func window(server: FakeServer? = nil) async throws -> (MailWindowModel, AccountSession, AppModel) {
        let (app, session) = try await signedInApp(server: server)
        _ = await eventually { session.features.drive }
        let model = MailWindowModel(environment: app.environment)
        model.attach(to: session, restoring: .mailbox("mb1~inbox"))
        let list = try #require(model.list)
        _ = await eventually { !list.rows.isEmpty }
        return (model, session, app)
    }

    private func open(_ id: String, in model: MailWindowModel) async {
        model.list?.selectedIDs = [id]
        await model.reader?.open(emailId: id)
        await model.conversation?.open(emailId: id)
    }

    private func myFiles(_ session: AccountSession) async throws -> [String] {
        try await session.services.api.drive.list(view: .my).items.map(\.name)
    }

    // MARK: Availability

    @Test func theCommandsNeedAStoredAttachmentOfTheActiveMessage() async throws {
        let (model, _, _) = try await window()
        await open("m1", in: model)
        #expect(!model.canSaveAttachmentsToDrive)

        await open("m3", in: model)
        #expect(model.canSaveAttachmentsToDrive)

        let stored = Attachment(blobId: BlobRef(kind: .attachment, id: "inv1"), name: "a.pdf", type: "application/pdf", size: 1)
        let raw = Attachment(blobId: BlobRef(kind: .message, id: "m3"), name: "m3.eml", type: "message/rfc822", size: 1)
        #expect(model.driveSavable([stored, raw]) == [stored])
    }

    @Test func anAccountWithoutDriveAndExtrasIsNotOfferedTheCommands() async throws {
        let app = AppModel(configuration: UITesting.configuration(signedIn: false))
        await app.accounts.submitServer("mail.example.test")
        await app.accounts.submitCredentials(email: "passkey@example.test", password: "secret")
        await app.accounts.submitAppPassword("app-password-ok")
        let session = try #require(app.environment.activeSession)
        #expect(await eventually { session.profile != nil })
        #expect(!session.features.drive && !session.features.extras)

        let model = MailWindowModel(environment: app.environment)
        model.attach(to: session, restoring: .mailbox("mb1~inbox"))
        let list = try #require(model.list)
        _ = await eventually { !list.rows.isEmpty }
        await open("m3", in: model)
        #expect(!model.activeAttachments.isEmpty)
        #expect(!model.canSaveAttachmentsToDrive)
        #expect(model.driveSavable(model.activeAttachments).isEmpty)
    }

    // MARK: Request and notices

    @Test func theMenuSavesTheAttachmentAndTheNoticeOffersToShowIt() async throws {
        let (model, session, _) = try await window()
        await open("m3", in: model)
        #expect(try await myFiles(session).contains("invoice-2026-11.pdf") == false)

        model.saveAttachmentsToDrive()
        #expect(await eventually { model.notice?.action != nil })
        #expect(model.notice?.isError == false)
        #expect(model.notice?.message == String(localized: "“invoice-2026-11.pdf” saved to Drive."))
        #expect(model.notice?.action?.title == String(localized: "Show in Drive"))
        #expect(try await myFiles(session).contains("invoice-2026-11.pdf"))
    }

    @Test func savingTheSameAttachmentAgainSaysItIsAlreadyThere() async throws {
        let (model, session, _) = try await window()
        await open("m3", in: model)
        let attachment = try #require(model.activeAttachments.first)

        let first = await model.saveToDrive([attachment], ofMessage: "m3")
        #expect(first.items.count == 1 && first.alreadySaved == 0 && first.failure == nil)
        let second = await model.saveToDrive([attachment], ofMessage: "m3")
        #expect(second.items == first.items && second.alreadySaved == 1)
        #expect(model.notice?.message == String(localized: "“invoice-2026-11.pdf” is already in Drive."))
        #expect(try await myFiles(session).filter { $0 == "invoice-2026-11.pdf" }.count == 1)
    }

    @Test func showInDriveOpensMyFilesWithTheSavedFile() async throws {
        let (app, session) = try await signedInApp()
        _ = await eventually { session.features.drive }
        let scratch = FileManager.default.temporaryDirectory.appending(path: "AttachmentDrive-\(UUID().uuidString)")
        let model = MailWindowModel(environment: app.environment, driveHub: DriveHub(environment: app.environment, scratch: scratch))
        model.attach(to: session, restoring: .mailbox("mb1~inbox"))
        _ = await eventually { model.list?.rows.isEmpty == false }
        await open("m3", in: model)

        model.saveAttachmentsToDrive()
        #expect(await eventually { model.notice?.action != nil })
        let action = try #require(model.notice?.action)
        action.run()

        #expect(model.sidebarSelection == .drive(.my))
        let workspace = try #require(model.drive)
        #expect(await eventually { workspace.browser.rows.map(\.entry.name).contains("invoice-2026-11.pdf") })
    }

    @Test func aFullDriveIsExplainedAndSavesNothing() async throws {
        let (model, session, _) = try await window()
        await open("m3", in: model)
        let heavy = Attachment(blobId: BlobRef(kind: .attachment, id: "quota-1"), name: "huge.zip", type: "application/zip", size: 9)

        let result = await model.saveToDrive([heavy], ofMessage: "m3")
        #expect(result.failure == .quota && result.items.isEmpty)
        #expect(model.notice?.isError == true)
        #expect(model.notice?.message == String(localized: "Your Drive is full. Free up space in Drive, then try again."))
        #expect(model.notice?.action == nil)
        #expect(try await myFiles(session).contains("huge.zip") == false)
    }

    @Test func aLostConnectionIsExplained() async throws {
        let server = FakeServer()
        let (model, _, _) = try await window(server: server)
        await open("m3", in: model)
        server.isOffline.withLock { $0 = true }

        model.saveAttachmentsToDrive()
        #expect(await eventually { model.notice?.isError == true })
        #expect(model.notice?.message == String(localized: "You are offline. Try again when the connection is back."))
    }

    @Test func anAttachmentTheServerDoesNotKnowIsNotFound() async throws {
        let (model, _, _) = try await window()
        await open("m3", in: model)
        let unknown = Attachment(blobId: BlobRef(kind: .attachment, id: "nfx-none"), name: "x.pdf", type: "application/pdf", size: 1)

        let result = await model.saveToDrive([unknown], ofMessage: "m3")
        #expect(result.failure == .notFound)
        #expect(model.notice?.message == String(localized: "This message or attachment does not exist any more."))
    }

    @Test func aFailureAfterSomeFilesWereSavedSaysHowManyMadeIt() async throws {
        let (model, _, _) = try await window()
        await open("m3", in: model)
        let good = try #require(model.activeAttachments.first)
        let heavy = Attachment(blobId: BlobRef(kind: .attachment, id: "quota-1"), name: "huge.zip", type: "application/zip", size: 9)

        let result = await model.saveToDrive([good, heavy], ofMessage: "m3")
        #expect(result.items.count == 1 && result.failure == .quota)
        #expect(model.notice?.isError == true)
        #expect(model.notice?.message.hasPrefix(String(localized: "Saved \(1) of \(2) to Drive. ")) == true)
    }
}
