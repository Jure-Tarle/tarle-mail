import Foundation
import Testing
import TMModel
import TMStore
@testable import TMFeatures

/// The models follow the store's own change notifications: no `notifyChanged()` after a write.
@MainActor
struct StoreChangeFeedTests {
    @Test func aMessageListShowsAnApplyingSyncBatchWithoutManualNotify() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await f.store.upsertEmails([email("e1", at: 100)])
        let list = MessageListModel(session: f.session, selection: .allInboxes)
        await list.start()
        #expect(list.rows.map(\.id) == ["e1"])

        try await f.store.apply(SyncBatch(emails: [email("e2", at: 200), email("e3", in: sentId, at: 300)]))
        #expect(try await eventually { list.rows.map(\.id) == ["e2", "e1"] })

        try await f.store.apply(SyncBatch(emails: [email("e1", at: 100, keywords: [.flagged])], deletedEmailIds: ["e2"]))
        #expect(try await eventually { list.rows.map(\.id) == ["e1"] && list.rows.first?.isFlagged == true })
        list.stop()
    }

    @Test func theFlaggedViewFollowsTheStoreAcrossMailboxes() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let list = MessageListModel(session: f.session, selection: .flagged)
        await list.start()

        try await f.store.apply(
            SyncBatch(emails: [
                email("a", at: 10, keywords: [.flagged]), email("b", in: sentId, at: 20, keywords: [.flagged, .seen]),
                email("c", at: 30),
            ]))
        #expect(try await eventually { list.rows.map(\.id) == ["b", "a"] })

        try await f.store.upsertEmails([email("c", at: 30, keywords: [.flagged]), email("a", at: 10)])
        #expect(try await eventually { list.rows.map(\.id) == ["c", "b"] })
        list.stop()
    }

    @Test func theSidebarShowsNewCountsWithoutManualNotify() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let model = MailboxListModel(session: f.session)
        await model.start()
        #expect(model.groups.first?.unreadCount == 2)
        try await f.store.upsertMailboxes([mailbox(inboxId, role: .inbox, unread: 8, total: 9)])
        #expect(try await eventually { model.groups.first?.unreadCount == 8 })
        model.stop()
    }

    @Test func theSidebarOnlyListensToMailboxAndEmailChanges() async throws {
        let f = try await Fixture.make()
        let sidebar = Counter()
        let sidebarTask = count(f.session.changes(of: [.mailboxes, .emails()]), in: sidebar)
        let everything = Counter()
        let everythingTask = count(f.session.changes(), in: everything)

        try await f.store.upsertThreads([ThreadSummary(id: "t", emailIds: [], latestReceivedAt: baseDate)])
        try await f.store.upsertIdentities([jureIdentity])
        try await f.store.enqueue(OutboxItem(payload: .delete(emailId: "x"), createdAt: baseDate))
        try await f.store.setSyncState("s", for: "Email")
        #expect(try await eventually { everything.value >= 1 }, "changes() hears every region")
        try await Task.sleep(for: .milliseconds(100))
        #expect(sidebar.value == 0, "threads, identities, outbox and sync states do not reload the sidebar")

        try await f.store.upsertEmails([email("e1", at: 1)])
        #expect(try await eventually { sidebar.value == 1 })
        try await f.store.upsertMailboxes([mailbox(inboxId, role: .inbox, unread: 1)])
        #expect(try await eventually { sidebar.value == 2 })
        sidebarTask.cancel()
        everythingTask.cancel()
    }

    @Test func manualTriggersStillFireARestrictedSignal() async throws {
        let f = try await Fixture.make()
        let sidebar = Counter()
        let task = count(f.session.changes(of: [.mailboxes]), in: sidebar)
        f.session.notifyChanged()
        #expect(try await eventually { sidebar.value == 1 })
        task.cancel()
    }

    @Test func aSignalWithoutAStoreFiresOnlyOnSend() async throws {
        let signal = ChangeSignal()
        let fired = Counter()
        let task = count(signal.stream(), in: fired)
        try await Task.sleep(for: .milliseconds(50))
        #expect(fired.value == 0)
        signal.send()
        #expect(try await eventually { fired.value == 1 })
        task.cancel()
    }

    @Test func theFlaggedViewOfALargeCacheLoadsFast() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let ids = [inboxId, sentId, archiveId, folderId]
        for start in stride(from: 0, to: 20_000, by: 2_000) {
            try await f.store.upsertEmails((start..<start + 2_000).map { index in
                email(
                    "e\(index)", in: ids[index % 4], at: Double(index),
                    keywords: index.isMultiple(of: 10) ? [.flagged, .seen] : [.seen])
            })
        }
        let list = MessageListModel(session: f.session, selection: .flagged)
        let elapsed = await ContinuousClock().measure { await list.reload() }
        #expect(list.rows.count == 100 && list.hasMore)
        #expect(list.rows.first?.id == "e19990")
        #expect(elapsed < .milliseconds(200), "flagged view of 20,000 emails took \(elapsed)")
    }
}

/// Counts the values of `stream` until the returned task is cancelled.
private func count(_ stream: AsyncStream<Void>, in counter: Counter) -> Task<Void, Never> {
    Task {
        for await _ in stream { counter.increment() }
    }
}
