import Foundation
import Testing
import TMJMAP
import TMModel
import TMNetworking
import TMSync
@testable import TMFeatures

private let messageRow = #"""
{"id":"msg_1","userId":"u1","mailboxId":"mb1","folderId":null,"direction":"inbound","fromAddr":"Bob <bob@x.y>","toAddr":"anna@example.com",
 "subject":"Hi","snippet":"hello","status":"received","read":false,"starred":true,"snoozedUntil":"2026-12-01T08:00:00.000Z",
 "hasUnsubscribe":true,"scheduledAt":null,"threadId":null,"createdAt":"2026-11-20T10:00:00.000Z"}
"""#

@MainActor
struct MessageListModelTests {
    private func seed(_ f: Fixture) async throws {
        try await f.store.upsertEmails([
            email("e1", at: 100), email("e2", at: 90, keywords: [.seen]), email("e3", at: 80, keywords: [.flagged, .seen]),
            email("s1", in: sentId, at: 70, keywords: [.seen]), email("x1", in: sharedInbox, at: 95),
            email("d1", in: draftsId, at: 60, keywords: [.draft, .seen]),
        ])
    }

    private func model(
        _ f: Fixture, _ selection: MailSelection = .mailbox(inboxId), pageSize: Int = 100
    ) -> MessageListModel {
        MessageListModel(session: f.session, selection: selection, pageSize: pageSize)
    }

    // MARK: Loading

    @Test func listsAMailboxNewestFirst() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let list = model(f)
        await list.reload()
        #expect(list.rows.map(\.id) == ["e1", "e2", "e3"])
        #expect(list.state == .loaded)
        #expect(list.rows.first?.isUnread == true && list.rows.last?.isFlagged == true)
        #expect(list.rows.first?.capabilities.canMarkRead == true)
    }

    /// SwiftUI cancels a view's task when the view goes away for a moment while the app opens. The first read was then
    /// cancelled and the list showed a failure with no mail until the user went back and opened the mailbox again.
    @Test func aCancelledStartStillListsTheMail() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let list = model(f, .allInboxes)
        let start = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await list.start()
        }
        await start.value
        #expect(list.rows.map(\.id) == ["e1", "x1", "e2", "e3"])
        #expect(list.state == .loaded)
        list.stop()
    }

    /// The filter button: only unread or only flagged messages, in one mailbox and in the unified views; off again
    /// lists everything.
    @Test func filtersToUnreadOrFlagged() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let list = model(f)
        await list.reload()
        await list.setFilter(.unread)
        #expect(list.filter == .unread && list.rows.map(\.id) == ["e1"])
        await list.setFilter(.flagged)
        #expect(list.rows.map(\.id) == ["e3"])
        await list.setFilter(nil)
        #expect(list.rows.map(\.id) == ["e1", "e2", "e3"])

        let inboxes = model(f, .allInboxes)
        await inboxes.setFilter(.unread)
        #expect(inboxes.rows.map(\.id) == ["e1", "x1"])
        let flagged = model(f, .flagged)
        await flagged.setFilter(.unread)
        #expect(flagged.rows.isEmpty)
    }

    @Test func serverListsCannotBeFiltered() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let snoozed = model(f, .snoozed)
        #expect(!snoozed.canFilter)
        await snoozed.setFilter(.unread)
        #expect(snoozed.filter == nil)
    }

    /// While a search runs, its matches are the rows of the list, so swipes, selection and the edit bar work on them
    /// like on any list; a change shows at once, and ending the search brings the list back.
    @Test func searchResultsAreRowsTheActionsWorkOn() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let list = model(f, .sent)
        await list.reload()
        let matches = [email("e1", at: 100), email("e2", at: 90, keywords: [.seen])]
        await list.showSearchResults(matches)
        #expect(list.isShowingSearchResults && list.rows.map(\.id) == ["e1", "e2"])
        #expect(!list.hasMore && !list.canFilter)

        list.selectedIDs = ["e1", "e2"]
        #expect(list.availability(of: .setFlagged(true)).isEnabled)
        await list.perform(.setFlagged(true))
        #expect(list.rows.allSatisfy { $0.isFlagged }, "the change shows in the results at once")

        await list.perform(.setRead(false), ids: ["e2"])
        #expect(list.rows.first { $0.id == "e2" }?.isUnread == true)

        await list.showSearchResults([])
        #expect(list.rows.isEmpty && list.state == .loaded, "no match is an empty result, not an empty mailbox")
        await list.showSearchResults(nil)
        #expect(!list.isShowingSearchResults && list.rows.map(\.id) == ["s1"])
    }

    @Test func unifiedViewsMergeTheirMailboxes() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let inboxes = model(f, .allInboxes)
        await inboxes.reload()
        #expect(inboxes.rows.map(\.id) == ["e1", "x1", "e2", "e3"])
        let flagged = model(f, .flagged)
        await flagged.reload()
        #expect(flagged.rows.map(\.id) == ["e3"])
        let drafts = model(f, .drafts)
        await drafts.reload()
        #expect(drafts.rows.map(\.id) == ["d1"])
        let sent = model(f, .sent)
        await sent.reload()
        #expect(sent.rows.map(\.id) == ["s1"])
    }

    @Test func emptyMailboxAfterASyncIsEmpty() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        try await f.runSession()
        let list = model(f, .mailbox(archiveId))
        await list.reload()
        #expect(list.state == .empty && list.rows.isEmpty)
        await f.session.stop()
    }

    @Test func loadingBeforeTheFirstSync() async throws {
        let f = try await Fixture.make()
        let list = model(f, .mailbox(archiveId))
        await list.reload()
        #expect(list.state == .loading)
    }

    @Test func offlineWithoutCacheIsFailureAndWithCacheKeepsTheRows() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.service.setError(.http(.transport(.notConnectedToInternet)))
        await f.session.start()
        #expect(try await eventually { f.session.syncStatus == .offline })
        let archive = model(f, .mailbox(archiveId))
        await archive.reload()
        #expect(archive.state == .failed(.offline))
        let inbox = model(f)
        await inbox.reload()
        #expect(inbox.state == .loaded && inbox.isOffline && inbox.rows.count == 3)
        await f.session.stop()
    }

    @Test func revokedKeyIsReportedWhenNothingIsCached() async throws {
        let f = try await Fixture.make()
        f.service.setError(.http(.unauthorized(body: Data())))
        await f.session.start()
        #expect(try await eventually { f.session.needsSignIn })
        let list = model(f, .mailbox(archiveId))
        await list.reload()
        #expect(list.state == .failed(.unauthorized))
        await f.session.stop()
    }

    @Test func snoozedMailNeedsTheExtrasKey() async throws {
        let f = try await Fixture.make(keyKind: .legacy, scopes: ["jmap"], profile: profileJSON(keyKind: "legacy", scopes: ["jmap"]))
        let list = model(f, .snoozed)
        await list.reload()
        #expect(list.state == .failed(.forbidden))
    }

    @Test func snoozedMailComesFromTheServerAndTakesNoCacheActions() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", "/api/v1/messages", #"{"messages":[\#(messageRow)],"total":1,"limit":50,"offset":0}"#)
        let list = model(f, .snoozed)
        await list.reload()
        #expect(list.state == .loaded)
        let row = try #require(list.rows.first)
        #expect(row.isServerBacked && row.email.from.first?.email == "bob@x.y" && row.isFlagged && row.isUnread)
        #expect(list.availability(of: .archive, ids: [row.id]) == .disabled(.notAvailableHere))
        #expect(!list.hasMore)
    }

    @Test func serverFailureOnAServerViewIsShown() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.fail("GET", "/api/v1/messages", .transport(.notConnectedToInternet))
        let list = model(f, .scheduled)
        await list.reload()
        #expect(list.state == .failed(.offline))
        f.http.fail("GET", "/api/v1/messages", .forbidden(body: Data()))
        await list.reload()
        #expect(list.state == .failed(.forbidden))
    }

    // MARK: Paging

    @Test func olderPagesComeFromTheCacheThenTheServer() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await f.store.upsertEmails((0..<25).map { email("a\($0)", in: archiveId, at: Double($0), keywords: [.seen]) })
        try await f.copyCacheToServer()
        let list = model(f, .mailbox(archiveId), pageSize: 10)
        await list.reload()
        #expect(list.rows.count == 10 && list.hasMore)
        #expect(list.rows.first?.id == "a24")

        await list.loadOlder()
        #expect(list.rows.count == 20 && list.hasMore)
        await list.loadOlder()
        #expect(list.rows.count == 25)
        // The cache is used up; the server has nothing older either.
        await list.loadOlder()
        #expect(list.rows.count == 25 && !list.hasMore)
        #expect(list.olderFailure == nil)
    }

    /// Open a mail, go back: meanwhile the storage limits ran. The list keeps its mail and can load the rest again.
    @Test func theStorageLimitsNeitherEmptyTheListNorEndIt() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await f.store.upsertEmails((0..<150).map { email("a\($0)", in: archiveId, at: Double($0), keywords: [.seen]) })
        try await f.copyCacheToServer()
        let list = model(f, .mailbox(archiveId), pageSize: 200)
        await list.reload()
        await list.loadOlder()
        #expect(list.rows.count == 150 && !list.hasMore)

        try await f.store.prune(mailboxId: archiveId, keepDays: 30, maxCount: 2_000)
        await list.reload()
        #expect(list.state == .loaded && list.rows.count == 100 && list.hasMore)
        await list.loadOlder()
        #expect(list.rows.count == 150)
    }

    @Test func offlineLoadOlderKeepsTheRowsAndReportsIt() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await f.store.upsertEmails((0..<5).map { email("a\($0)", in: archiveId, at: Double($0)) })
        let list = model(f, .mailbox(archiveId), pageSize: 5)
        await list.reload()
        f.service.setError(.http(.transport(.notConnectedToInternet)))
        await list.loadOlder()
        #expect(list.rows.count == 5 && list.olderFailure == .offline && list.hasMore)
    }

    // MARK: Selection and new mail

    @Test func newMailIsHeldBackWhileRowsAreSelected() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let list = model(f)
        await list.reload()
        list.selectedIDs = ["e2"]

        try await f.store.upsertEmails([email("n1", at: 200)])
        await list.reload()

        #expect(list.rows.map(\.id) == ["e1", "e2", "e3"])
        #expect(list.selectedIDs == ["e2"])
        #expect(list.newMailCount == 1)

        await list.showNewMail()
        #expect(list.rows.map(\.id) == ["n1", "e1", "e2", "e3"])
        #expect(list.newMailCount == 0 && list.selectedIDs == ["e2"])
    }

    @Test func newMailAppearsAtOnceWhenNothingHoldsTheList() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let list = model(f)
        await list.reload()
        try await f.store.upsertEmails([email("n1", at: 200)])
        await list.reload()
        #expect(list.rows.first?.id == "n1" && list.newMailCount == 0)

        list.holdsNewMail = true
        try await f.store.upsertEmails([email("n2", at: 300)])
        await list.reload()
        #expect(list.rows.first?.id == "n1" && list.newMailCount == 1)
    }

    @Test func selectionDropsRowsThatLeftTheList() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let list = model(f)
        await list.reload()
        list.selectedIDs = ["e1", "e3"]
        try await f.store.deleteEmails(ids: ["e3"])
        await list.reload()
        #expect(list.selectedIDs == ["e1"])
    }

    // MARK: Actions

    private func run(_ f: Fixture) async {
        await f.session.services.outbox.process()
    }

    @Test func archiveMovesToTheArchiveFolderOfTheMailbox() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let list = model(f)
        await list.reload()
        list.selectedIDs = ["e1"]
        #expect(list.availability(of: .archive) == .enabled)

        await list.perform(.archive)
        // Optimistic: gone from the list before the server answered.
        #expect(list.rows.map(\.id) == ["e2", "e3"] && list.selectedIDs.isEmpty)
        await run(f)
        #expect(f.service.updates.count == 1)
        #expect(f.service.updates.first?.0 == "e1")
        #expect(f.service.updates.first?.1 == .move(to: archiveId))
    }

    @Test func spamAndNotSpamMoveBetweenInboxAndJunk() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        try await f.store.upsertEmails([email("j1", in: junkId, at: 10)])
        let inbox = model(f)
        await inbox.reload()
        await inbox.perform(.markSpam, ids: ["e2"])
        let junk = model(f, .mailbox(junkId))
        await junk.reload()
        #expect(junk.rows.map(\.id) == ["e2", "j1"])
        #expect(junk.availability(of: .markSpam, ids: ["j1"]) == .disabled(.alreadyDone))
        await junk.perform(.notSpam, ids: ["j1"])
        await run(f)
        let moves = f.service.updates.map(\.1)
        #expect(moves == [.move(to: junkId), .move(to: inboxId)])
    }

    @Test func deleteGoesToTrashAndFromTrashItIsPermanent() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        try await f.store.upsertEmails([email("t1", in: trashId, at: 10)])
        let inbox = model(f)
        await inbox.reload()
        #expect(!inbox.deleteIsPermanent(ids: ["e1"]))
        await inbox.perform(.delete, ids: ["e1"])
        let trash = model(f, .mailbox(trashId))
        await trash.reload()
        #expect(trash.deleteIsPermanent(ids: ["t1"]))
        await trash.perform(.delete, ids: ["t1"])
        await run(f)
        #expect(f.service.updates.first?.1 == .move(to: trashId))
        #expect(f.service.destroyed == ["t1"])
    }

    @Test func flagAndReadChangeKeywords() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let list = model(f)
        await list.reload()
        await list.perform(.setFlagged(true), ids: ["e1", "e2"])
        await list.perform(.setRead(true), ids: ["e1"])
        #expect(list.rows.first?.isFlagged == true && list.rows.first?.isUnread == false)
        // Already unread: nothing to do.
        #expect(list.availability(of: .setRead(false), ids: ["e1"]) == .enabled)
        #expect(list.availability(of: .setRead(true), ids: ["e1"]) == .disabled(.alreadyDone))
        await run(f)
        let changes = f.service.updates.map(\.1)
        #expect(changes.contains(.keywords(add: [.flagged], remove: [])))
        #expect(changes.contains(.keywords(add: [.seen], remove: [])))
    }

    @Test func moveStaysInsideTheMailbox() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let list = model(f)
        await list.reload()
        #expect(list.availability(of: .move(to: folderId), ids: ["e1"]) == .enabled)
        #expect(list.availability(of: .move(to: sharedInbox), ids: ["e1"]) == .disabled(.otherMailbox))
        #expect(list.availability(of: .move(to: inboxId), ids: ["e1"]) == .disabled(.alreadyDone))
    }

    @Test func nothingSelectedDisablesEveryAction() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let list = model(f)
        await list.reload()
        for action in [MailAction.archive, .delete, .markSpam, .setFlagged(true), .setRead(true)] {
            #expect(list.availability(of: action) == .disabled(.nothingSelected))
        }
    }

    // MARK: Permissions

    @Test func readOnlyMailboxDisablesEveryAction() async throws {
        let f = try await Fixture.make(profile: profileJSON(sharedPermission: "read_only"))
        try await seed(f)
        let list = model(f, .mailbox(sharedInbox))
        await list.reload()
        let denied = ActionAvailability.disabled(.noPermission(.readOnly))
        for action in [MailAction.archive, .delete, .markSpam, .move(to: "mb2~archive"), .setFlagged(true), .setRead(true)] {
            #expect(list.availability(of: action, ids: ["x1"]) == denied)
        }
        await list.perform(.archive, ids: ["x1"])
        await list.perform(.setFlagged(true), ids: ["x1"])
        #expect(try await f.store.outbox().isEmpty)
        #expect(f.service.updates.isEmpty)
    }

    @Test func aReadOnlyPermissionOverridesPermissiveRights() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.permissions.update(["mb1": .readOnly])
        let list = model(f)
        await list.reload()
        #expect(list.availability(of: .archive, ids: ["e1"]) == .disabled(.noPermission(.readOnly)))
        #expect(list.rows.first?.capabilities.canSend == false)
    }

    @Test func aSelectionWithOneForbiddenRowIsDisabled() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let list = model(f, .allInboxes)
        await list.reload()
        #expect(list.availability(of: .archive, ids: ["e1"]) == .enabled)
        #expect(list.availability(of: .archive, ids: ["e1", "x1"]) == .disabled(.noPermission(.readOnly)))
    }

    // MARK: Rollback

    @Test func aRefusedActionIsRolledBackAndSurfaced() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        try await f.copyCacheToServer()
        f.service.setUpdateOutcome(.rejected(SetRejection(type: "forbidden", description: "no access")))
        f.service.holdUpdates(true)
        let list = model(f)
        await list.start()

        await list.perform(.setFlagged(true), ids: ["e1"])
        #expect(list.rows.first?.isFlagged == true)
        f.service.holdUpdates(false)
        await run(f)

        #expect(try await eventually { list.lastError != nil })
        let error = try #require(list.lastError)
        #expect(error.emailIds == ["e1"] && error.kind == .setKeywords && error.isForbidden)
        #expect(try await eventually { list.rows.first?.isFlagged == false })
        list.dismissError()
        #expect(list.lastError == nil)
        list.stop()
    }
}
