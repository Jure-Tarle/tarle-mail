import Foundation
import GRDB
import Testing
import TMModel

@testable import TMStore

/// Subscribes to `regions`, runs `work`, and returns every change the work published, in order. A write to a sentinel
/// region afterwards marks the end of the stream so far: writes are published before they return, so nothing else can
/// follow the work.
@discardableResult
func recordChanges(
    of store: AccountStore, regions: Set<StoreRegion>, during work: () async throws -> Void
) async throws -> [StoreChange] {
    let useThreads = regions.contains(.identities)
    let sentinel: StoreRegion = useThreads ? .threads : .identities
    let stream = store.changes(of: regions.union([sentinel]))
    try await work()
    if useThreads {
        try await store.upsertThreads([ThreadSummary(id: "sentinel", emailIds: [], latestReceivedAt: Date(timeIntervalSince1970: 0))])
    } else {
        try await store.upsertIdentities([Identity(id: IdentityID(mailboxId: "s", address: "s@x.org"), name: "S", email: "s@x.org")])
    }
    var recorded: [StoreChange] = []
    for await change in stream {
        if change.regions.contains(sentinel) && !regions.contains(sentinel) { break }
        recorded.append(change)
    }
    return recorded
}

@Suite struct StoreChangeTests {
    let store = try! AccountStore.inMemory()
    let allButSentinel: Set<StoreRegion> = [.mailboxes, .emails(), .threads, .outbox]

    @Test func aSyncBatchIsOneChangeWithItsRegionsAndMailboxes() async throws {
        let changes = try await recordChanges(of: store, regions: allButSentinel) {
            try await store.apply(
                SyncBatch(
                    mailboxes: [makeMailbox("mb~inbox", role: .inbox), makeMailbox("mb~sent", role: .sent)],
                    emails: [makeEmail("1"), makeEmail("2", mailboxes: ["mb~sent"]), makeEmail("3")],
                    threads: [ThreadSummary(id: "t-1", emailIds: ["1"], latestReceivedAt: Date(timeIntervalSince1970: 1))],
                    states: ["Email": "s1"]))
        }
        #expect(changes == [StoreChange(regions: [.mailboxes, .emails(), .threads], mailboxIds: ["mb~inbox", "mb~sent"])])
    }

    @Test func aBatchOfOnlySyncStatesPublishesNothing() async throws {
        let changes = try await recordChanges(of: store, regions: allButSentinel) {
            try await store.apply(SyncBatch(states: ["Email": "s1"]))
            try await store.setSyncState("s2", for: "Mailbox")
        }
        #expect(changes.isEmpty)
    }

    @Test func readsPublishNothing() async throws {
        try await store.apply(SyncBatch(mailboxes: [makeMailbox("mb~inbox")], emails: [makeEmail("1")]))
        let changes = try await recordChanges(of: store, regions: allButSentinel) {
            _ = try await store.mailboxes()
            _ = try await store.emails(inMailbox: "mb~inbox", limit: 10)
            _ = try await store.email(id: "1")
            _ = try await store.search("x")
            _ = try await store.outbox()
            _ = try await store.syncState(for: "Email")
            _ = try await store.emails(withKeyword: .flagged, limit: 10)
        }
        #expect(changes.isEmpty)
    }

    @Test func aRolledBackBatchPublishesNothing() async throws {
        try await store.database.write { try $0.execute(sql: "DROP TABLE thread") }
        let changes = try await recordChanges(of: store, regions: [.mailboxes, .emails()]) {
            await #expect(throws: (any Error).self) {
                try await store.apply(
                    SyncBatch(
                        mailboxes: [makeMailbox("mb~inbox")], emails: [makeEmail("1")],
                        threads: [ThreadSummary(id: "t-1", emailIds: ["1"], latestReceivedAt: Date())]))
            }
        }
        #expect(changes.isEmpty)
    }

    @Test func emailChangesNameTheMailboxesTheyTouch() async throws {
        try await store.upsertEmails([makeEmail("1", mailboxes: ["mb~inbox", "mb~f~a"])])
        let changes = try await recordChanges(of: store, regions: [.emails()]) {
            // Moves out of both old mailboxes and into a new one.
            try await store.upsertEmails([makeEmail("1", mailboxes: ["mb~archive"])])
            try await store.deleteEmails(ids: ["1"])
        }
        #expect(changes.count == 2)
        #expect(changes[0].mailboxIds == ["mb~inbox", "mb~f~a", "mb~archive"])
        #expect(changes[1].mailboxIds == ["mb~archive"], "a delete names the mailboxes the emails were in")
    }

    @Test func aSubscriptionToOneMailboxHearsOnlyAboutThatMailbox() async throws {
        try await store.upsertEmails([makeEmail("1", mailboxes: ["mb~inbox"])])
        let inboxStream = store.changes(of: [.emails(mailboxId: "mb~inbox")])
        let sentStream = store.changes(of: [.emails(mailboxId: "mb~sent")])
        let anywhereStream = store.changes(of: [.emails(mailboxId: nil)])

        try await store.upsertEmails([makeEmail("2", mailboxes: ["mb~inbox"])])
        try await store.upsertEmails([makeEmail("3", mailboxes: ["mb~f~x"])])
        try await store.enqueueApplyingLocally(
            OutboxItem(payload: .move(emailId: "1", from: "mb~inbox", to: "mb~sent"), createdAt: Date(timeIntervalSince1970: 1)))
        store.changeHub.finish()
        var inbox: [StoreChange] = []
        var sent: [StoreChange] = []
        var anywhere: [StoreChange] = []
        for await change in inboxStream { inbox.append(change) }
        for await change in sentStream { sent.append(change) }
        for await change in anywhereStream { anywhere.append(change) }
        #expect(inbox.count == 2, "email 2 arrived, email 1 left")
        #expect(sent.count == 1, "email 1 arrived")
        #expect(anywhere.count == 3)
        #expect(sent[0].regions == [.emails(mailboxId: "mb~sent")])
    }

    @Test func anOptimisticChangeIsOneChangeOfOutboxAndEmails() async throws {
        try await store.upsertEmails([makeEmail("1")])
        let item = OutboxItem(payload: .setKeywords(emailId: "1", add: [.flagged], remove: []), createdAt: Date(timeIntervalSince1970: 1))
        let changes = try await recordChanges(of: store, regions: [.emails(), .outbox]) {
            try await store.enqueueApplyingLocally(item)
        }
        #expect(changes == [StoreChange(regions: [.emails(), .outbox], mailboxIds: ["mb~inbox"])])
    }

    @Test func outboxUpdatesPublishOnlyWhenARowChanged() async throws {
        var item = OutboxItem(payload: .delete(emailId: "1"), createdAt: Date(timeIntervalSince1970: 1))
        let ghost = OutboxItem(payload: .delete(emailId: "ghost"), createdAt: Date(timeIntervalSince1970: 1))
        let changes = try await recordChanges(of: store, regions: [.outbox, .emails()]) {
            try await store.enqueue(item)
            _ = try await store.claimOutbox(id: item.id)
            _ = try await store.claimOutbox(id: item.id)
            _ = try await store.claimOutbox(id: ghost.id)
            _ = try await store.requeueOutbox(id: ghost.id, lastError: nil)
            _ = try await store.updateOutbox(ghost)
            try await store.deleteOutbox(id: ghost.id)
            _ = try await store.requeueOutbox(id: item.id, lastError: "x")
            item.attempts = 3
            _ = try await store.updateOutbox(item)
            _ = try await store.setOutboxProgress("p", id: item.id)
            try await store.deleteOutbox(id: item.id)
        }
        // enqueue, claim, requeue, update, progress, delete.
        #expect(changes.count == 6)
        #expect(changes.allSatisfy { $0.regions == Set<StoreRegion>([.outbox]) })
    }

    @Test func aFailedItemRollsBackEmailsInTheSameChange() async throws {
        let item = OutboxItem(payload: .setKeywords(emailId: "1", add: [.flagged], remove: []), createdAt: Date(timeIntervalSince1970: 1))
        try await store.upsertEmails([makeEmail("1")])
        try await store.enqueueApplyingLocally(item)
        let changes = try await recordChanges(of: store, regions: [.emails(), .outbox]) {
            try await store.failOutbox(
                id: item.id, lastError: "no", progress: nil, refreshed: [makeEmail("1")], missingEmailIds: [])
        }
        #expect(changes == [StoreChange(regions: [.emails(), .outbox], mailboxIds: ["mb~inbox"])])
    }

    @Test func pruneNamesItsMailbox() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try await store.upsertEmails([
            makeEmail("old", received: now.addingTimeInterval(-100 * 86_400)), makeEmail("new", received: now),
            makeEmail("other", mailboxes: ["mb~sent"], received: now),
        ])
        let none = try await recordChanges(of: store, regions: [.emails()]) {
            try await store.prune(mailboxId: "mb~sent", keepDays: 30, maxCount: 10, keepNewest: 0, now: now)
        }
        #expect(none.isEmpty, "nothing was removed")
        let changes = try await recordChanges(of: store, regions: [.emails()]) {
            try await store.prune(mailboxId: "mb~inbox", keepDays: 30, maxCount: 10, keepNewest: 0, now: now)
        }
        #expect(changes == [StoreChange(regions: [.emails()], mailboxIds: ["mb~inbox"])])
    }

    @Test func removingMailboxesAndIdentitiesAndThreads() async throws {
        let identity = Identity(id: IdentityID(mailboxId: "mb", address: "a@x.org"), name: "A", email: "a@x.org")
        try await store.apply(
            SyncBatch(
                mailboxes: [makeMailbox("mb~f~x")], emails: [makeEmail("1", mailboxes: ["mb~f~x"])],
                threads: [ThreadSummary(id: "t", emailIds: ["1"], latestReceivedAt: Date(timeIntervalSince1970: 1))],
                identities: [identity]))
        let first = try await recordChanges(of: store, regions: [.mailboxes, .emails(), .threads]) {
            try await store.deleteMailboxes(ids: ["mb~f~x"])
            try await store.deleteThreads(ids: ["t"])
            try await store.deleteThreads(ids: ["t"])
        }
        #expect(first.count == 2)
        #expect(first[0] == StoreChange(regions: [.mailboxes, .emails()], mailboxIds: ["mb~f~x"]))
        #expect(first[1].regions == [.threads])

        let second = try await recordChanges(of: store, regions: [.identities]) {
            try await store.deleteIdentities(ids: [identity.id])
            try await store.deleteIdentities(ids: [identity.id])
            try await store.apply(SyncBatch(identities: [identity]))
            try await store.apply(SyncBatch(identities: []))
        }
        #expect(second.count == 3, "delete, replace, replace with none; the repeated delete changed nothing")
    }

    @Test func destroyingTheStoreEndsTheStreams() async throws {
        let directory = makeTempDirectory()
        let local = try AccountStore(directory: directory)
        let stream = local.changes(of: [.emails()])
        try await local.upsertEmails([makeEmail("1")])
        try local.destroy()
        var count = 0
        for await _ in stream { count += 1 }
        #expect(count == 1)
    }

    @Test func aStoppedConsumerLeavesNoSubscription() async throws {
        var stream: AsyncStream<StoreChange>? = store.changes(of: [.emails()])
        var iterator = stream?.makeAsyncIterator()
        try await store.upsertEmails([makeEmail("1")])
        #expect(await iterator?.next() != nil)
        iterator = nil
        stream = nil
        try await store.upsertEmails([makeEmail("2")])
        #expect(store.changeHub.subscriptionCount == 0)
    }
}
