import Foundation
import Testing
import TMFeatures
import TMServerAPI
@testable import TarleMail

/// The Drive column of the Mac app on top of the fake server (plans/01 M8.1 to M8.4): the models the views read, not
/// the views themselves.
@MainActor
@Suite("Drive")
struct DriveTests {
    private func scratchDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "DriveTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func transfers(for session: AccountSession, directory: URL? = nil) -> DriveTransfers {
        let root = directory ?? scratchDirectory()
        return DriveTransfers(session: session, directory: root, scratch: root.appending(path: "scratch"))
    }

    private func workspace(_ view: DriveView = .my) async throws -> (DriveWorkspace, AccountSession, DriveTransfers) {
        let (_, session) = try await signedInApp()
        #expect(await eventually { session.features.drive })
        let transfers = transfers(for: session)
        let workspace = DriveWorkspace(session: session, transfers: transfers, view: view)
        #expect(await eventually { workspace.browser.state == .loaded })
        return (workspace, session, transfers)
    }

    private func file(_ name: String, _ text: String, in folder: URL? = nil) throws -> URL {
        let directory = folder ?? scratchDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    // MARK: Table

    @Test func tableShowsFoldersFirstAndSortsByTheChosenColumn() async throws {
        let (workspace, _, _) = try await workspace()
        #expect(workspace.browser.rows.map(\.id) == ["d-photos", "d-projects", "d-notes", "d-report"])

        workspace.browser.sortKey = .size
        workspace.browser.sortAscending = false
        // Folders stay on top; files by size, the larger first.
        #expect(workspace.browser.rows.map(\.id) == ["d-photos", "d-projects", "d-report", "d-notes"])

        workspace.show(.shared)
        #expect(await eventually { workspace.browser.view == .shared && workspace.browser.state == .loaded })
        #expect(workspace.browser.sortKey == .size)
        #expect(workspace.browser.rows.map(\.id) == ["d-team", "d-budget"])
    }

    @Test func openingAFolderShowsItsPathAndContent() async throws {
        let (workspace, _, _) = try await workspace()
        workspace.open(folder: "d-projects")
        #expect(await eventually { workspace.browser.path.map(\.id) == ["d-projects"] && workspace.browser.rows.map(\.id) == ["d-plan"] })
        workspace.open(folder: nil)
        #expect(await eventually { workspace.browser.path.isEmpty && workspace.browser.rows.count == 4 })
    }

    @Test func searchAndTypeFilterNarrowTheListing() async throws {
        let (workspace, _, _) = try await workspace()
        workspace.setTypeFilter(.documents)
        #expect(await eventually { workspace.browser.rows.map(\.id) == ["d-photos", "d-projects", "d-notes", "d-report"] })
        workspace.updateSearch("rep")
        #expect(await eventually { workspace.browser.rows.map(\.id) == ["d-report"] })
        #expect(workspace.browser.isFiltering)
    }

    @Test func storageBarNumbersComeFromTheListing() async throws {
        let (workspace, _, _) = try await workspace()
        #expect(workspace.browser.storageUsed > 0)
        #expect(workspace.browser.storageLimit == FakeDrive.storageLimit)
        #expect(workspace.browser.storageFraction != nil)
    }

    // MARK: Availability

    @Test func menusFollowTheRoleAndSayWhyAnActionIsClosed() async throws {
        let (workspace, _, _) = try await workspace()
        let own = workspace.browser.rows.filter { !$0.isFolder }
        for action in [DriveAction.rename, .move, .trash, .share, .download] {
            #expect(DriveAvailability.reason(for: action, rows: own) == nil)
        }
        #expect(DriveAvailability.reason(for: .restore, rows: own) != nil)
        #expect(DriveAvailability.reason(for: .download, rows: workspace.browser.rows) != nil)

        workspace.show(.shared)
        #expect(await eventually { workspace.browser.view == .shared && workspace.browser.state == .loaded })
        let shared = workspace.browser.rows.filter { !$0.isFolder }
        #expect(DriveAvailability.reason(for: .download, rows: shared) == nil)
        for action in [DriveAction.rename, .trash, .share, .move] {
            #expect(DriveAvailability.reason(for: action, rows: shared) != nil)
        }
        #expect(DriveAvailability.reason(for: .rename, rows: []) != nil)

        workspace.show(.trash)
        #expect(await eventually { workspace.browser.view == .trash && workspace.browser.state == .loaded })
        let trashed = workspace.browser.rows
        #expect(DriveAvailability.reason(for: .restore, rows: trashed) == nil)
        #expect(DriveAvailability.reason(for: .deletePermanently, rows: trashed) == nil)
        #expect(DriveAvailability.reason(for: .rename, rows: trashed) != nil)
    }

    @Test func trashAndRestoreMoveARowBetweenPlaces() async throws {
        let (workspace, _, _) = try await workspace()
        workspace.trash(["d-notes"])
        #expect(await eventually { !workspace.browser.rows.contains { $0.id == "d-notes" } })
        workspace.show(.trash)
        #expect(await eventually { workspace.browser.rows.contains { $0.id == "d-notes" } })
        workspace.restore(["d-notes"])
        #expect(await eventually { !workspace.browser.rows.contains { $0.id == "d-notes" } })
    }

    @Test func deletingForGoodNeedsTheConfirmationPrompt() async throws {
        let (workspace, _, _) = try await workspace(.trash)
        workspace.askToDeleteForGood(["d-old"])
        #expect(workspace.prompt == .deleteForGood(ids: ["d-old"], label: "old-draft.txt"))
        #expect(workspace.browser.rows.contains { $0.id == "d-old" })
        workspace.deleteForGood(["d-old"])
        #expect(await eventually { workspace.browser.state == .empty })
    }

    @Test func renameAndMoveGoThroughTheBrowser() async throws {
        let (workspace, _, _) = try await workspace()
        workspace.renamingID = "d-notes"
        workspace.rename("d-notes", to: "ideas.txt")
        #expect(workspace.renamingID == nil)
        #expect(await eventually { workspace.browser.rows.contains { $0.entry.name == "ideas.txt" } })
        workspace.move(["d-report"], to: "d-projects")
        #expect(await eventually { !workspace.browser.rows.contains { $0.id == "d-report" } })
        let targets = await workspace.browser.moveTargets(for: ["d-projects"])
        #expect(targets?.map(\.id) == ["d-photos"])
    }

    // MARK: Upload

    @Test func uploadFromURLsQueuesFilesAndFoldersIntoTheOpenFolder() async throws {
        let (workspace, _, transfers) = try await workspace()
        let single = try file("hello.txt", "hello")
        let folder = scratchDirectory().appending(path: "Trip", directoryHint: .isDirectory)
        _ = try file("a.txt", "A", in: folder)
        _ = try file("b.txt", "B", in: folder)

        workspace.upload([single, folder])
        #expect(workspace.showsTransfers)
        #expect(await eventually { transfers.uploads.items.count == 3 })
        await transfers.uploads.waitUntilIdle()
        #expect(transfers.uploads.items.allSatisfy { $0.state == .done })
        #expect(await eventually { workspace.browser.rows.contains { $0.entry.name == "hello.txt" } && workspace.browser.rows.contains { $0.entry.name == "Trip" } })
    }

    @Test func uploadIsRefusedWhereNothingCanBeAdded() async throws {
        let (workspace, _, transfers) = try await workspace(.shared)
        #expect(await eventually { workspace.browser.state == .loaded })
        workspace.upload([try file("x.txt", "x")])
        try await Task.sleep(for: .milliseconds(100))
        #expect(transfers.uploads.items.isEmpty)
        #expect(!workspace.browser.canAddItems)
    }

    @Test func aFullStorageStopsTheUploadWithAQuotaFailureAndRetryIsOffered() async throws {
        let (_, _, transfers) = try await workspace()
        await transfers.upload([try file("quota-test.bin", "data")], into: nil)
        await transfers.uploads.waitUntilIdle()
        #expect(transfers.uploads.items.first?.state == .failed(.quotaExceeded))
        #expect(transfers.uploads.quotaExceeded)
        #expect(UploadFailure.quotaExceeded.message.isEmpty == false)
    }

    @Test func theQueueComesBackAfterARestart() async throws {
        let (_, session) = try await signedInApp()
        let directory = scratchDirectory()
        let first = transfers(for: session, directory: directory)
        await first.upload([try file("quota-restart.bin", "data")], into: nil)
        await first.uploads.waitUntilIdle()
        #expect(first.uploads.items.count == 1)

        let second = transfers(for: session, directory: directory)
        #expect(second.uploads.items.map(\.name) == ["quota-restart.bin"])
        #expect(second.uploads.items.first?.state == .failed(.quotaExceeded))
    }

    @Test func accessStoreKeepsOnlyWhatIsQueued() throws {
        let store = scratchDirectory().appending(path: "access.json")
        let url = try file("kept.txt", "k")
        let access = UploadAccessStore(fileURL: store)
        access.retain([url])
        access.restore()
        access.prune(keeping: [url])
        access.prune(keeping: [])
        let saved = try JSONDecoder().decode([String: Data].self, from: Data(contentsOf: store))
        #expect(saved.isEmpty)
    }

    // MARK: Download and preview

    @Test func downloadingAFileWritesItsContentAndTracksProgress() async throws {
        let (workspace, _, transfers) = try await workspace()
        let report = try #require(workspace.browser.rows.first { $0.id == "d-report" })
        let destination = scratchDirectory().appending(path: "Report.pdf")
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let id = transfers.downloads.download(report.entry, to: destination)
        await transfers.downloads.waitUntilIdle()
        #expect(transfers.downloads.transfers.first { $0.id == id }?.state == .done)
        #expect(try String(contentsOf: destination, encoding: .utf8) == "Contents of Report.pdf\n")
    }

    @Test func quickLookDownloadsToTheScratchFolder() async throws {
        let (workspace, _, transfers) = try await workspace()
        let notes = try #require(workspace.browser.rows.first { $0.id == "d-notes" })
        workspace.quickLook(notes)
        #expect(await eventually { workspace.previewURL != nil })
        let url = try #require(workspace.previewURL)
        #expect(url.path.hasPrefix(transfers.scratch.path))
        #expect(url.lastPathComponent == "notes.txt")
        #expect(try String(contentsOf: url, encoding: .utf8) == "Contents of notes.txt\n")
        // A folder has nothing to preview.
        workspace.previewURL = nil
        workspace.quickLook(try #require(workspace.browser.rows.first { $0.id == "d-projects" }))
        #expect(!workspace.isPreparingPreview)
    }

    @Test func aFileDraggedOutDownloadsWhenTheFinderAsks() async throws {
        let (workspace, _, _) = try await workspace()
        let report = try #require(workspace.browser.rows.first { $0.id == "d-report" })
        let item = workspace.dragItem(for: report)
        #expect(item.ids == ["d-report"])
        let url = try await #require(item.file).fetch()
        #expect(url.lastPathComponent == "Report.pdf")
        let folder = try #require(workspace.browser.rows.first { $0.id == "d-projects" })
        #expect(workspace.dragItem(for: folder).file == nil)
    }

    @Test func draggedRowsTravelAsTextAndComeBackAsIds() async throws {
        let item = DriveDragItem(ids: ["b", "a"])
        let data = try await item.exported(as: .utf8PlainText)
        #expect(String(decoding: data, as: UTF8.self) == "tarlemail-drive:a,b")
        let back = try await DriveDragItem(importing: data, contentType: .utf8PlainText)
        #expect(back.ids == ["a", "b"])
        await #expect(throws: (any Error).self) { _ = try await DriveDragItem(importing: Data("hello".utf8), contentType: .utf8PlainText) }
    }

    @Test func freeNamesCountUpInsteadOfOverwriting() throws {
        let folder = scratchDirectory()
        _ = try file("a.txt", "1", in: folder)
        #expect(DriveWorkspace.freeURL(for: "b.txt", in: folder).lastPathComponent == "b.txt")
        #expect(DriveWorkspace.freeURL(for: "a.txt", in: folder).lastPathComponent == "a 2.txt")
        #expect(DriveTransfers.safeName("../x/y") == ".._x_y")
    }

    // MARK: Sharing

    @Test func sharingShowsTheLinkNoticeOnlyWhileTheLinkIsOn() async throws {
        let (workspace, session, _) = try await workspace()
        let report = try #require(workspace.browser.rows.first { $0.id == "d-report" })
        let sharing = SharingModel(session: session, item: report.entry)
        await sharing.load()
        #expect(sharing.state == .loaded)
        #expect(!sharing.linkNeverExpires)
        #expect(sharing.linkURL == nil)

        await sharing.setLink(enabled: true)
        #expect(sharing.linkNeverExpires)
        #expect(sharing.linkURL?.path == "/d/tok-d-report")

        await sharing.setLink(enabled: false)
        #expect(!sharing.linkNeverExpires)
    }

    @Test func sharingAddsAPersonWithAnEditRoleAndRemovesThem() async throws {
        let (workspace, session, _) = try await workspace()
        let report = try #require(workspace.browser.rows.first { $0.id == "d-report" })
        let sharing = SharingModel(session: session, item: report.entry)
        await sharing.load()
        #expect(await sharing.add(email: "grace@example.test", role: .edit))
        #expect(sharing.shares.map(\.role) == [.edit])
        #expect(!(await sharing.add(email: "nobody@example.test", role: .view)))
        #expect(sharing.problem != nil)
        let share = try #require(sharing.shares.first)
        #expect(await sharing.remove(share))
        #expect(sharing.shares.isEmpty)
    }

    @Test func sharingSuggestsContactsWhileTyping() async throws {
        let (workspace, session, _) = try await workspace()
        let report = try #require(workspace.browser.rows.first { $0.id == "d-report" })
        let sharing = SharingModel(session: session, item: report.entry)
        await sharing.searchContacts("gra")
        #expect(sharing.suggestions.map(\.email).contains("grace@example.test"))
    }

    @Test func sharingIsClosedForItemsOfOthers() async throws {
        let (workspace, session, _) = try await workspace(.shared)
        let budget = try #require(workspace.browser.rows.first { $0.id == "d-budget" })
        #expect(!budget.allows(.share))
        workspace.share(budget)
        #expect(workspace.sharing == nil)
        let sharing = SharingModel(session: session, item: budget.entry)
        #expect(sharing.state == .notOwner)
    }

    // MARK: Window

    @Test func theSidebarOpensDrivePlacesAndGoesBackToMail() async throws {
        let (app, session) = try await signedInApp()
        #expect(await eventually { session.features.drive })
        let hub = DriveHub(environment: app.environment, scratch: scratchDirectory())
        let model = MailWindowModel(environment: app.environment, driveHub: hub)
        model.attach(to: session, restoring: .allInboxes)
        model.resumeDriveTransfers()

        model.selectSidebar(.drive(.shared))
        #expect(model.sidebarSelection == .drive(.shared))
        #expect(model.title == String(localized: DriveView.shared.title))
        #expect(model.drive?.view == .shared)
        let workspace = try #require(model.drive)

        model.selectSidebar(.drive(.trash))
        #expect(model.drive === workspace)
        #expect(model.drive?.view == .trash)

        model.selectSidebar(.mail(.allInboxes))
        #expect(model.drive == nil)
        #expect(model.sidebarSelection == .mail(.allInboxes))
        #expect(model.availability(of: .archive).isEnabled == false)
    }

    @Test func theStoredSelectionKnowsDrivePlaces() {
        for place in DriveView.sidebarOrder {
            #expect(DriveView(storageKey: place.storageKey) == place)
        }
        #expect(DriveView(storageKey: "mailbox:abc") == nil)
        #expect(DriveView(storageKey: "drive:nope") == nil)
        #expect(MailSelection(storageKey: "drive:my") == nil)
    }
}
