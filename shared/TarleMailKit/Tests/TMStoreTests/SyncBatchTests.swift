import Foundation
import GRDB
import Testing
import TMModel

@testable import TMStore

@Suite struct SyncBatchTests {
    let store = try! AccountStore.inMemory()

    @Test func writesDataAndStatesTogether() async throws {
        try await store.apply(
            SyncBatch(
                mailboxes: [makeMailbox("mb~inbox", role: .inbox)], emails: [makeEmail("1")],
                threads: [ThreadSummary(id: "t-1", emailIds: ["1"], latestReceivedAt: Date(timeIntervalSince1970: 1))],
                identities: [Identity(id: IdentityID(mailboxId: "mb", address: "a@example.com"), name: "A", email: "a@example.com")],
                states: ["Email": "s2", "Mailbox": "s2"]))
        #expect(try await store.email(id: "1") != nil)
        #expect(try await store.thread(id: "t-1") != nil)
        #expect(try await store.identities().count == 1)
        #expect(try await store.syncState(for: "Email") == "s2")
        #expect(try await store.syncState(for: "Mailbox") == "s2")
    }

    @Test func aFailingBatchLeavesDataAndStatesUntouched() async throws {
        try await store.setSyncState("s1", for: "Email")
        try await store.database.write { try $0.execute(sql: "DROP TABLE thread") }
        await #expect(throws: (any Error).self) {
            try await store.apply(
                SyncBatch(
                    emails: [makeEmail("1")],
                    threads: [ThreadSummary(id: "t-1", emailIds: ["1"], latestReceivedAt: Date())],
                    states: ["Email": "s2"]))
        }
        #expect(try await store.email(id: "1") == nil)
        #expect(try await store.syncState(for: "Email") == "s1")
    }

    @Test func replacingMailboxesDropsStaleOnesButKeepsMailThatMovedOut() async throws {
        try await store.upsertMailboxes([makeMailbox("mb~inbox", role: .inbox), makeMailbox("mb~f~old")])
        try await store.upsertEmails([makeEmail("moved", mailboxes: ["mb~f~old"]), makeEmail("gone", mailboxes: ["mb~f~old"])])
        try await store.storeBody(EmailBody(emailId: "moved", text: "kept", fetchedAt: Date()))

        try await store.apply(
            SyncBatch(
                mailboxes: [makeMailbox("mb~inbox", role: .inbox)], replacesAllMailboxes: true,
                emails: [makeEmail("moved", mailboxes: ["mb~inbox"])]))
        #expect(try await store.mailboxes().map(\.id) == ["mb~inbox"])
        #expect(try await store.email(id: "gone") == nil)
        #expect(try await store.body(emailId: "moved")?.text == "kept")
    }

    @Test func identitiesAreReplacedAsAWhole() async throws {
        let first = Identity(id: IdentityID(mailboxId: "mb", address: "a@example.com"), name: "A", email: "a@example.com")
        let second = Identity(id: IdentityID(mailboxId: "mb2", address: "b@example.com"), name: "B", email: "b@example.com")
        try await store.apply(SyncBatch(identities: [first, second]))
        try await store.apply(SyncBatch(identities: [first]))
        #expect(try await store.identities() == [first])
        try await store.apply(SyncBatch())
        #expect(try await store.identities() == [first], "nil keeps the identities")
    }

    @Test func queuedChangesSurviveServerData() async throws {
        try await store.upsertEmails([makeEmail("1"), makeEmail("2")])
        try await store.enqueueApplyingLocally(
            OutboxItem(payload: .setKeywords(emailId: "1", add: [.seen], remove: []), createdAt: Date()))
        try await store.enqueueApplyingLocally(
            OutboxItem(payload: .move(emailId: "2", from: "mb~inbox", to: "mb~archive"), createdAt: Date()))
        #expect(try await store.email(id: "1")?.keywords == [.seen])

        try await store.apply(SyncBatch(emails: [makeEmail("1", keywords: [.flagged]), makeEmail("2")]))
        #expect(try await store.email(id: "1")?.keywords == [.seen, .flagged])
        #expect(try await store.email(id: "2")?.mailboxIds == ["mb~archive"])
        #expect(try await store.outbox().count == 2)
    }

    @Test func queuedDeleteKeepsTheEmailOut() async throws {
        try await store.upsertEmails([makeEmail("1")])
        try await store.enqueueApplyingLocally(OutboxItem(payload: .delete(emailId: "1"), createdAt: Date()))
        #expect(try await store.email(id: "1") == nil)
        try await store.apply(SyncBatch(emails: [makeEmail("1")]))
        #expect(try await store.email(id: "1") == nil)
    }
}

@Suite struct OutboxProcessingStoreTests {
    let store = try! AccountStore.inMemory()

    func queued() async throws -> OutboxItem {
        let item = OutboxItem(payload: .delete(emailId: "x"), createdAt: Date())
        try await store.enqueue(item)
        return item
    }

    @Test func claimingCountsTheAttemptAndExcludesCancelling() async throws {
        let item = try await queued()
        let claimed = try #require(try await store.claimOutbox(id: item.id))
        #expect(claimed.item.state == .inFlight)
        #expect(claimed.item.attempts == 1)
        #expect(try await store.claimOutbox(id: item.id) == nil)
        #expect(try await store.cancelPendingOutbox(id: item.id) == nil)

        try await store.requeueOutbox(id: item.id, lastError: "offline")
        #expect(try await store.outbox().first?.lastError == "offline")
        #expect(try await store.cancelPendingOutbox(id: item.id)?.id == item.id)
        #expect(try await store.claimOutbox(id: item.id) == nil)
        #expect(try await store.outbox().isEmpty)
    }

    @Test func progressBlocksCancellingAndSurvivesARestart() async throws {
        let item = try await queued()
        _ = try await store.claimOutbox(id: item.id)
        #expect(try await store.setOutboxProgress(#"{"submissionAttempted":true}"#, id: item.id))
        #expect(try await store.resetInFlightOutbox() == 1)
        let entry = try #require(try await store.outbox().first)
        #expect(entry.item.state == .pending)
        #expect(entry.progress == #"{"submissionAttempted":true}"#)
        #expect(try await store.cancelPendingOutbox(id: item.id) == nil)
    }

    @Test func failingRestoresTheServerVersionAndReplaysTheRest() async throws {
        try await store.upsertEmails([makeEmail("1")])
        let rejected = OutboxItem(payload: .setKeywords(emailId: "1", add: [.flagged], remove: []), createdAt: Date())
        let later = OutboxItem(
            payload: .setKeywords(emailId: "1", add: [.seen], remove: []), createdAt: Date().addingTimeInterval(1))
        try await store.enqueueApplyingLocally(rejected)
        try await store.enqueueApplyingLocally(later)
        #expect(try await store.email(id: "1")?.keywords == [.flagged, .seen])

        try await store.failOutbox(
            id: rejected.id, lastError: "forbidden", progress: nil, refreshed: [makeEmail("1")], missingEmailIds: [])
        #expect(try await store.email(id: "1")?.keywords == [.seen])
        let failed = try await store.outbox(states: [.failed])
        #expect(failed.map(\.id) == [rejected.id])
        #expect(failed.first?.lastError == "forbidden")
    }

    @Test func pendingPayloadsCanBeUpdated() async throws {
        let draft = Draft(messageId: "m@x", updatedAt: Date(timeIntervalSince1970: 1))
        let item = OutboxItem(payload: .saveDraft(draft), createdAt: Date())
        try await store.enqueue(item)
        var saved = draft
        saved.emailId = "server-1"
        #expect(try await store.updatePendingOutboxPayload(.saveDraft(saved), id: item.id))
        #expect(try await store.outbox().first?.item.payload == .saveDraft(saved))
        _ = try await store.claimOutbox(id: item.id)
        #expect(try await store.updatePendingOutboxPayload(.saveDraft(draft), id: item.id) == false)
    }
}
