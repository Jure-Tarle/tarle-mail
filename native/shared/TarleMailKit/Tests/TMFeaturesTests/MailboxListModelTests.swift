import Foundation
import Testing
import TMJMAP
import TMModel
import TMNetworking
import TMSync
@testable import TMFeatures

@MainActor
struct MailboxListModelTests {
    private func entry(_ model: MailboxListModel, _ id: String) -> SidebarEntry? {
        model.favorites.first { $0.id == "favorite:\(id)" }
    }

    // MARK: Loaded

    @Test func favoritesCoverAllInboxesAndTheUnifiedFolders() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let model = MailboxListModel(session: f.session)
        await model.reload()

        #expect(model.state == .loaded)
        #expect(model.favorites.map(\.selection) == [.allInboxes, .flagged, .snoozed, .scheduled, .drafts, .sent])
        // Unread of both inboxes, total of both Drafts folders.
        #expect(entry(model, "inboxes")?.count == .unread(5))
        #expect(entry(model, "drafts")?.count == .total(1))
    }

    /// A start that SwiftUI cancels while the app opens still lists the mailboxes.
    @Test func aCancelledStartStillListsTheMailboxes() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let model = MailboxListModel(session: f.session)
        let start = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await model.start()
        }
        await start.value
        #expect(model.state == .loaded)
        #expect(entry(model, "inboxes") != nil)
        model.stop()
    }

    @Test func snoozedAndScheduledNeedTheExtras() async throws {
        let f = try await Fixture.make(keyKind: .legacy, scopes: ["jmap"], profile: profileJSON(keyKind: "legacy", scopes: ["jmap"]))
        let model = MailboxListModel(session: f.session)
        await model.reload()
        #expect(model.favorites.map(\.selection) == [.allInboxes, .flagged, .drafts, .sent])
    }

    @Test func extrasCountsComeFromTheServer() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let zero = #"{"total":0,"unread":0}"#
        f.http.json(
            "GET", "/api/v1/messages/counts",
            """
            {"counts":{"folders":{"inbox":\(zero),"starred":\(zero),"snoozed":{"total":4,"unread":1},"sent":\(zero),
            "scheduled":{"total":2,"unread":0},"drafts":\(zero),"archived":\(zero),"spam":\(zero),"trash":\(zero)},
            "customFolders":{},"mailboxes":[]}}
            """)
        let model = MailboxListModel(session: f.session)
        await model.reload()
        #expect(try await eventually { model.snoozedCount == 4 && model.scheduledCount == 2 })
        #expect(entry(model, "snoozed")?.count == .total(4))
        #expect(entry(model, "scheduled")?.count == .total(2))
    }

    @Test func eachMailboxIsOneGroupWithItsFolders() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let model = MailboxListModel(session: f.session)
        await model.reload()

        #expect(model.groups.map(\.id) == ["mb1", "mb2"])
        let own = model.groups[0]
        #expect(own.name == "jure@example.com" && !own.isShared && own.permission == .fullAccess)
        #expect(own.roleFolders.compactMap(\.role) == [.inbox, .drafts, .sent, .archive, .junk, .trash])
        #expect(own.unreadCount == 2)
        #expect(own.roleFolders.first?.count == .unread(2))
    }

    @Test func sharedMailboxShowsItsPermissionBadge() async throws {
        let f = try await Fixture.make(profile: profileJSON(sharedPermission: "send_as"))
        let model = MailboxListModel(session: f.session)
        await model.reload()
        let shared = try #require(model.groups.last)
        #expect(shared.id == "mb2" && shared.isShared && shared.name == "team@example.com" && shared.displayName == "Team")
        #expect(shared.permission == .sendAs)
        #expect(shared.unreadCount == 3)
    }

    /// The sidebar lists mailboxes automatically, by address, or in the user's own order; a mailbox not yet placed
    /// in that order comes last.
    @Test func groupsSortAutomaticallyAlphabeticallyOrByHand() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let model = MailboxListModel(session: f.session)
        await model.reload()
        let groups = model.groups
        #expect(groups.ordered(by: .automatic).map(\.id) == ["mb1", "mb2"])
        #expect(groups.ordered(by: .alphabetical).map(\.name) == ["jure@example.com", "team@example.com"])
        #expect(groups.ordered(by: .custom, custom: ["mb2", "mb1"]).map(\.id) == ["mb2", "mb1"])
        #expect(groups.ordered(by: .custom, custom: ["mb2"]).map(\.id) == ["mb2", "mb1"])
        #expect(groups.ordered(by: .custom, custom: []).map(\.id) == ["mb1", "mb2"])
    }

    @Test func slashesInAFolderNameNestThemInTheTree() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let model = MailboxListModel(session: f.session)
        await model.reload()
        let folders = try #require(model.groups.first).customFolders
        #expect(folders.map(\.title) == ["Projects", "2024"])
        #expect(folders.map(\.depth) == [0, 1])
        #expect(folders.last?.count == .unread(1))
        #expect(folders.last?.selection == .mailbox(folderId))
    }

    @Test func withoutTheProfileEveryMailboxIsPlain() async throws {
        let f = try await Fixture.make()
        let model = MailboxListModel(session: f.session)
        await model.reload()
        #expect(model.groups.allSatisfy { !$0.isShared && $0.permission == nil })
    }

    // MARK: States

    @Test func loadingUntilTheFirstSyncPassIsDone() async throws {
        let f = try await Fixture.make(seeded: false)
        let model = MailboxListModel(session: f.session)
        await model.reload()
        #expect(model.state == .loading)
        #expect(model.favorites.count == 6)
    }

    @Test func emptyAccountAfterASyncShowsEmpty() async throws {
        let f = try await Fixture.make(seeded: false)
        let model = MailboxListModel(session: f.session)
        await model.start()
        try await f.runSession()
        #expect(try await eventually { model.state == .empty })
        model.stop()
        await f.session.stop()
    }

    @Test func offlineWithoutACacheIsAFailureWithOfflineText() async throws {
        let f = try await Fixture.make(seeded: false)
        f.service.setError(.http(.transport(.notConnectedToInternet)))
        let model = MailboxListModel(session: f.session)
        await model.start()
        await f.session.start()
        #expect(try await eventually { model.state == .failed(.offline) })
        #expect(model.statusText == String(localized: "Offline"))
        model.stop()
        await f.session.stop()
    }

    @Test func offlineWithACacheStillShowsTheSidebar() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.service.setError(.http(.transport(.notConnectedToInternet)))
        let model = MailboxListModel(session: f.session)
        await model.start()
        await f.session.start()
        #expect(try await eventually { f.session.syncStatus == .offline })
        await model.reload()
        #expect(model.state == .loaded && model.groups.count == 2)
        model.stop()
        await f.session.stop()
    }

    @Test func revokedKeyIsAFailureWithoutACache() async throws {
        let f = try await Fixture.make(seeded: false)
        f.service.setError(.http(.unauthorized(body: Data())))
        let model = MailboxListModel(session: f.session)
        await model.start()
        await f.session.start()
        #expect(try await eventually { model.state == .failed(.unauthorized) })
        #expect(model.statusText == String(localized: "Sign in again"))
        model.stop()
        await f.session.stop()
    }

    @Test func followsChangesToTheCache() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let model = MailboxListModel(session: f.session)
        await model.start()
        #expect(model.groups.first?.unreadCount == 2)
        try await f.store.upsertMailboxes([mailbox(inboxId, role: .inbox, unread: 7, total: 9)])
        f.session.notifyChanged()
        #expect(try await eventually { model.groups.first?.unreadCount == 7 })
        model.stop()
    }
}
