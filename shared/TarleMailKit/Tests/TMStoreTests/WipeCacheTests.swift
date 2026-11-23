import Foundation
import Testing
import TMModel

@testable import TMStore

@Suite struct WipeCacheTests {
    let store = try! AccountStore.inMemory()

    func fill() async throws {
        try await store.apply(
            SyncBatch(
                mailboxes: [makeMailbox("mb~inbox", role: .inbox), makeMailbox("mb~sent", role: .sent)],
                emails: [makeEmail("1", preview: "findme", keywords: [.seen]), makeEmail("2", mailboxes: ["mb~sent"])],
                threads: [ThreadSummary(id: "t-1", emailIds: ["1"], latestReceivedAt: Date(timeIntervalSince1970: 1))],
                identities: [Identity(id: IdentityID(mailboxId: "mb", address: "me@x.org"), name: "Me", email: "me@x.org")],
                states: ["Mailbox": "m1", "Email": "e1", "Thread": "t1"]))
        try await store.storeBody(EmailBody(emailId: "1", text: "bodytext", fetchedAt: Date(timeIntervalSince1970: 1)))
    }

    @Test func removesEverythingTheSyncWrote() async throws {
        try await fill()
        try await store.wipeCache()

        #expect(try await store.mailboxes().isEmpty)
        #expect(try await store.allEmailIds().isEmpty)
        #expect(try await store.allThreadIds().isEmpty)
        #expect(try await store.identities().isEmpty)
        #expect(try await store.body(emailId: "1") == nil)
        #expect(try await store.search("bodytext").isEmpty)
        #expect(try await store.search("findme").isEmpty)
        #expect(try await store.emails(withKeyword: .seen, limit: 10).isEmpty)
        for key in ["Mailbox", "Email", "Thread"] { #expect(try await store.syncState(for: key) == nil) }
    }

    @Test func keepsTheOutboxWithItsDrafts() async throws {
        try await fill()
        let draft = Draft(subject: "Unsent", messageId: "<m@x.org>", updatedAt: Date(timeIntervalSince1970: 5))
        let items = [
            OutboxItem(payload: .saveDraft(draft), createdAt: Date(timeIntervalSince1970: 1)),
            OutboxItem(payload: .send(draft, sendAfter: Date(timeIntervalSince1970: 9)), createdAt: Date(timeIntervalSince1970: 2)),
            OutboxItem(payload: .delete(emailId: "x"), createdAt: Date(timeIntervalSince1970: 3), state: .failed),
        ]
        for item in items { try await store.enqueue(item) }

        try await store.wipeCache()

        #expect(try await store.outbox().map(\.item) == items)
    }

    @Test func publishesOneChangeForTheRegionsThatHadData() async throws {
        try await fill()
        let stream = store.changes(of: [.mailboxes, .emails(), .threads, .identities, .outbox])
        try await store.wipeCache()
        // The outbox write marks the end of what the wipe published.
        try await store.enqueue(OutboxItem(payload: .delete(emailId: "x"), createdAt: Date()))
        var recorded: [StoreChange] = []
        for await change in stream {
            recorded.append(change)
            if change.regions.contains(.outbox) { break }
        }
        #expect(
            recorded.first
                == StoreChange(
                    regions: [.mailboxes, .emails(), .threads, .identities], mailboxIds: ["mb~inbox", "mb~sent"]))
        #expect(recorded.count == 2)
    }

    @Test func onAnEmptyCacheItPublishesNothingAndWorksAgain() async throws {
        let changes = try await recordChanges(of: store, regions: [.mailboxes, .emails(), .threads, .outbox]) {
            try await store.wipeCache()
        }
        #expect(changes.isEmpty)

        try await fill()
        try await store.wipeCache()
        try await fill()
        #expect(try await store.allEmailIds().count == 2)
    }
}
