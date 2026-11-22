import Foundation
import Testing
import TMModel
import TMStore
@testable import TMFeatures

@MainActor
struct MailboxFolderActionsTests {
    /// A started sidebar over the seeded cache, with the cache copied to the fake server so the sync after an action
    /// changes nothing.
    private func make(profile: String? = profileJSON()) async throws -> (Fixture, MailboxListModel) {
        let f = try await Fixture.make(profile: profile)
        try await f.copyCacheToServer()
        let model = MailboxListModel(session: f.session)
        await model.reload()
        return (f, model)
    }

    // MARK: Create

    @Test func createsAFolderInTheMailbox() async throws {
        let (f, model) = try await make()
        #expect(model.canManageFolders(in: "mb1"))
        let created = await model.createFolder(name: "  Reports ", in: "mb1")
        #expect(created)
        #expect(model.folderFailure == nil)
        #expect(f.backend.folderCalls == ["create Reports in mb1"])
    }

    @Test func aNestedFolderCarriesThePathOfItsParent() async throws {
        let (f, model) = try await make()
        // `mb1~f~top` is named `Projects`.
        let created = await model.createFolder(name: "Reports", parent: "mb1~f~top", in: "mb1")
        #expect(created)
        #expect(f.backend.folderCalls == ["create Projects/Reports in mb1"])
    }

    @Test func aParentFromAnotherMailboxOrASystemFolderIsRefused() async throws {
        let (f, model) = try await make()
        #expect(await !model.createFolder(name: "X", parent: inboxId, in: "mb1"))
        #expect(model.folderFailure != nil)
        #expect(await !model.createFolder(name: "X", parent: "mb2~f~other", in: "mb1"))
        #expect(f.backend.folderCalls.isEmpty)
    }

    @Test func unusableNamesNeverReachTheServer() async throws {
        let (f, model) = try await make()
        #expect(await !model.createFolder(name: "   ", in: "mb1"))
        #expect(await !model.createFolder(name: "a/b", in: "mb1"))
        // Same name as the nested `Projects/2024`, in another case.
        #expect(await !model.createFolder(name: "projects", in: "mb1"))
        #expect(f.backend.folderCalls.isEmpty)
        if case .failed? = model.folderFailure {} else { Issue.record("expected a failure message, got \(String(describing: model.folderFailure))") }
    }

    @Test func managingNeedsFullAccess() async throws {
        let (f, model) = try await make()
        // `mb2` is shared read only for this user.
        #expect(!model.canManageFolders(in: "mb2"))
        #expect(!model.canManageFolders(in: "mb2~inbox"))
        #expect(await !model.createFolder(name: "X", in: "mb2"))
        #expect(model.folderFailure == .forbidden)
        #expect(await !model.renameFolder("mb2~f~x", to: "Y"))
        #expect(await !model.deleteFolder("mb2~f~x"))
        #expect(f.backend.folderCalls.isEmpty)
    }

    @Test func withoutTheProfileNothingIsAllowed() async throws {
        let (f, model) = try await make(profile: nil)
        #expect(!model.canManageFolders(in: "mb1"))
        #expect(await !model.createFolder(name: "X", in: "mb1"))
        #expect(model.folderFailure == .forbidden)
        #expect(f.backend.folderCalls.isEmpty)
    }

    // MARK: Rename

    @Test func renamesTheLastPathComponent() async throws {
        let (f, model) = try await make()
        #expect(await model.renameFolder(folderId, to: "2025"))
        #expect(f.backend.folderCalls == ["rename \(folderId)=Projects/2025"])
    }

    @Test func renamingAParentRenamesTheFoldersBelowIt() async throws {
        let (f, model) = try await make()
        #expect(await model.renameFolder("mb1~f~top", to: "Work"))
        #expect(f.backend.folderCalls == ["rename \(folderId)=Work/2024,mb1~f~top=Work"])
    }

    @Test func renamingToTheSameOrAnExistingNameChangesNothing() async throws {
        let (f, model) = try await make()
        #expect(await model.renameFolder("mb1~f~top", to: "Projects"))
        #expect(f.backend.folderCalls.isEmpty)
        try await f.store.upsertMailboxes([mailbox("mb1~f~other", name: "Projects/Archive")])
        await model.reload()
        // `Projects/Archive` is taken, case ignored; a slash would nest.
        #expect(await !model.renameFolder(folderId, to: "archive"))
        #expect(await !model.renameFolder(folderId, to: "2024/x"))
        #expect(f.backend.folderCalls.isEmpty)
    }

    @Test func systemFoldersCannotBeRenamedOrDeleted() async throws {
        let (f, model) = try await make()
        #expect(await !model.renameFolder(inboxId, to: "Mail"))
        #expect(await !model.deleteFolder(inboxId))
        #expect(await !model.deleteFolder(rootId))
        #expect(f.backend.folderCalls.isEmpty)
    }

    // MARK: Delete and failures

    @Test func deletesAFolder() async throws {
        let (f, model) = try await make()
        #expect(await model.deleteFolder(folderId))
        #expect(f.backend.folderCalls == ["delete \(folderId)"])
    }

    @Test func aServerRefusalShowsAsTheFailureAndTheNextActionClearsIt() async throws {
        let (f, model) = try await make()
        f.backend.setFolderError(LoadFailure.failed("Folder has children"))
        #expect(await !model.deleteFolder(folderId))
        #expect(model.folderFailure == .failed("Folder has children"))
        f.backend.setFolderError(nil)
        #expect(await model.deleteFolder(folderId))
        #expect(model.folderFailure == nil)
    }

    // MARK: Mark all read

    @Test func marksEveryUnreadMessageOfTheMailboxRead() async throws {
        let (f, model) = try await make()
        var emails: [EmailSummary] = []
        for index in 0..<450 {
            emails.append(email("u\(index)", at: Double(index), keywords: index % 3 == 0 ? [.seen] : []))
        }
        emails.append(email("other", in: archiveId, at: 1))
        try await f.store.upsertEmails(emails)
        let unread = emails.filter { $0.mailboxIds == [inboxId] && $0.isUnread }.count

        #expect(unread == 300)
        #expect(await model.markAllRead(in: inboxId))
        #expect(try await f.store.emails(withoutKeyword: .seen, inMailbox: inboxId, limit: 1000).isEmpty)
        // Other mailboxes stay as they were.
        #expect(try await f.store.email(id: "other")?.isUnread == true)
        #expect(model.folderFailure == nil)
    }

    @Test func markAllReadNeedsTheRightToSetSeen() async throws {
        let (f, model) = try await make()
        try await f.store.upsertEmails([email("x1", in: sharedInbox, at: 5)])
        #expect(await !model.markAllRead(in: sharedInbox))
        #expect(model.folderFailure == .forbidden)
        #expect(try await f.store.email(id: "x1")?.isUnread == true)
    }

    // MARK: Capabilities

    @Test func servicesAnswerCapabilitiesOfACachedMailbox() async throws {
        let (f, _) = try await make()
        let own = await f.session.services.capabilities(ofMailbox: inboxId)
        #expect(own.canMarkRead && own.canFlag && own.canMove && own.canSend)
        let shared = await f.session.services.capabilities(ofMailbox: sharedInbox)
        #expect(!shared.canMarkRead && !shared.canMove && shared.permission == .readOnly)
        let unknown = await f.session.services.capabilities(ofMailbox: "mb9~inbox")
        #expect(unknown == .none)
    }
}
