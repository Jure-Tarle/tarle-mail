import Foundation
import GRDB
import Testing
import TMModel

@testable import TMStore

@Suite struct KeywordQueryTests {
    let store = try! AccountStore.inMemory()

    func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + seconds) }

    @Test func listsEmailsWithAKeywordFromEveryMailboxNewestFirst() async throws {
        try await store.upsertEmails([
            makeEmail("a", received: at(1), keywords: [.flagged]),
            makeEmail("b", mailboxes: ["mb~sent"], received: at(3), keywords: [.flagged, .seen]),
            makeEmail("c", received: at(2), keywords: [.seen]),
            makeEmail("shared", mailboxes: ["mb~inbox", "mb~f~x"], received: at(4), keywords: [.flagged]),
            makeEmail("tie-1", received: at(3), keywords: [.flagged]),
        ])
        let flagged = try await store.emails(withKeyword: .flagged, limit: 10)
        #expect(flagged.map(\.id) == ["shared", "tie-1", "b", "a"])
        #expect(flagged[0].mailboxIds == ["mb~inbox", "mb~f~x"], "one row per email, with all its mailboxes")
        #expect(flagged[2].keywords == [.flagged, .seen])
        #expect(try await store.emails(withKeyword: Keyword(rawValue: "$none"), limit: 10).isEmpty)
    }

    @Test func pagesWithACursorWithoutGapsOrRepeats() async throws {
        try await store.upsertEmails((1...25).map {
            makeEmail("e\($0)", received: at(Double($0 / 3)), keywords: $0.isMultiple(of: 2) ? [.flagged] : [])
        })
        var cursor: EmailCursor?
        var seen: [String] = []
        while true {
            let page = try await store.emails(withKeyword: .flagged, limit: 4, before: cursor)
            if page.isEmpty { break }
            seen += page.map(\.id)
            cursor = EmailCursor(page[page.count - 1])
        }
        let all = try await store.emails(withKeyword: .flagged, limit: 100).map(\.id)
        #expect(seen == all)
        #expect(Set(seen) == Set((1...25).filter { $0.isMultiple(of: 2) }.map { "e\($0)" }))
    }

    @Test func followsKeywordChangesAndMovesAndDeletes() async throws {
        try await store.upsertEmails([makeEmail("1", keywords: [.flagged]), makeEmail("2")])
        #expect(try await store.emails(withKeyword: .flagged, limit: 10).map(\.id) == ["1"])

        try await store.upsertEmails([makeEmail("1"), makeEmail("2", keywords: [.flagged])])
        #expect(try await store.emails(withKeyword: .flagged, limit: 10).map(\.id) == ["2"])

        try await store.upsertEmails([makeEmail("2", mailboxes: ["mb~archive"], received: at(50), keywords: [.flagged])])
        let moved = try await store.emails(withKeyword: .flagged, limit: 10)
        #expect(moved.map(\.id) == ["2"] && moved[0].receivedAt == at(50), "the copied date follows the email")

        try await store.deleteEmails(ids: ["2"])
        #expect(try await store.emails(withKeyword: .flagged, limit: 10).isEmpty)
        let rows = try await store.database.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM email_keyword") }
        #expect(rows == 0, "deleting an email removes its keyword rows")
    }

    @Test func followsOptimisticChangesAndTheirRollback() async throws {
        try await store.upsertEmails([makeEmail("1")])
        let item = OutboxItem(payload: .setKeywords(emailId: "1", add: [.flagged], remove: []), createdAt: at(0))
        try await store.enqueueApplyingLocally(item)
        #expect(try await store.emails(withKeyword: .flagged, limit: 10).map(\.id) == ["1"])

        try await store.failOutbox(id: item.id, lastError: "no", progress: nil, refreshed: [makeEmail("1")], missingEmailIds: [])
        #expect(try await store.emails(withKeyword: .flagged, limit: 10).isEmpty)
    }

    @Test func dropsKeywordsWhenTheLastMailboxGoes() async throws {
        try await store.upsertMailboxes([makeMailbox("mb~f~x")])
        try await store.upsertEmails([
            makeEmail("only", mailboxes: ["mb~f~x"], keywords: [.flagged]),
            makeEmail("both", mailboxes: ["mb~inbox", "mb~f~x"], keywords: [.flagged]),
        ])
        try await store.deleteMailboxes(ids: ["mb~f~x"])
        #expect(try await store.emails(withKeyword: .flagged, limit: 10).map(\.id) == ["both"])

        try await store.prune(mailboxId: "mb~inbox", keepDays: 0, maxCount: 0)
        #expect(try await store.emails(withKeyword: .flagged, limit: 10).isEmpty)
    }

    @Test func listsAMailboxWithoutAKeyword() async throws {
        try await store.upsertEmails([
            makeEmail("unread-new", received: at(5)),
            makeEmail("read", received: at(4), keywords: [.seen]),
            makeEmail("unread-flagged", received: at(3), keywords: [.flagged]),
            makeEmail("unread-old", received: at(2)),
            makeEmail("elsewhere", mailboxes: ["mb~sent"], received: at(9)),
            makeEmail("shared", mailboxes: ["mb~inbox", "mb~sent"], received: at(1)),
        ])
        let unread = try await store.emails(withoutKeyword: .seen, inMailbox: "mb~inbox", limit: 10)
        #expect(unread.map(\.id) == ["unread-new", "unread-flagged", "unread-old", "shared"])

        let page = try await store.emails(withoutKeyword: .seen, inMailbox: "mb~inbox", limit: 2)
        let next = try await store.emails(withoutKeyword: .seen, inMailbox: "mb~inbox", limit: 2, before: EmailCursor(page[1]))
        #expect(page.map(\.id) + next.map(\.id) == unread.map(\.id))

        try await store.upsertEmails([makeEmail("unread-new", received: at(5), keywords: [.seen])])
        #expect(try await store.emails(withoutKeyword: .seen, inMailbox: "mb~inbox", limit: 10).map(\.id).first == "unread-flagged")
    }

    /// The filters of a mailbox list: unread (without `$seen`), flagged, or both at once, paged like the plain list.
    @Test func filtersAMailboxByKeywordsItHasAndLacks() async throws {
        try await store.upsertEmails([
            makeEmail("unread-new", received: at(5)),
            makeEmail("read-flagged", received: at(4), keywords: [.seen, .flagged]),
            makeEmail("unread-flagged", received: at(3), keywords: [.flagged]),
            makeEmail("unread-old", received: at(2)),
            makeEmail("elsewhere", mailboxes: ["mb~sent"], received: at(9), keywords: [.flagged]),
        ])
        let unread = try await store.emails(inMailbox: "mb~inbox", with: [], without: [.seen], limit: 10)
        #expect(unread.map(\.id) == ["unread-new", "unread-flagged", "unread-old"])
        let flagged = try await store.emails(inMailbox: "mb~inbox", with: [.flagged], without: [], limit: 10)
        #expect(flagged.map(\.id) == ["read-flagged", "unread-flagged"])
        let both = try await store.emails(inMailbox: "mb~inbox", with: [.flagged], without: [.seen], limit: 10)
        #expect(both.map(\.id) == ["unread-flagged"])

        let page = try await store.emails(inMailbox: "mb~inbox", with: [], without: [.seen], limit: 2)
        let next = try await store.emails(
            inMailbox: "mb~inbox", with: [], without: [.seen], limit: 2, before: EmailCursor(page[1]))
        #expect(page.map(\.id) + next.map(\.id) == unread.map(\.id))
    }
}

@Suite struct KeywordMigrationTests {
    @Test func upgradingV1ToCurrentKeepsDataAndBackfillsKeywords() async throws {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appending(path: AccountStore.databaseFileName).path

        // A database as the first release left it: schema v1 only, with a bit of everything in it.
        let old = try DatabasePool(path: path)
        try Schema.migrator.migrate(old, upTo: "v1")
        try await old.write { db in
            try db.execute(sql: """
                INSERT INTO mailbox VALUES ('mb~inbox', 'Inbox', NULL, 'inbox', 0, 2, 1,
                    '{"mayAddItems":true,"mayCreateChild":false,"mayDelete":false,"mayReadItems":true,"mayRemoveItems":true,"mayRename":false,"maySetKeywords":true,"maySetSeen":true,"maySubmit":true}');
                INSERT INTO email (id, threadId, keywords, fromAddresses, toAddresses, subject, receivedAt, preview, hasAttachment, size)
                VALUES ('e1', 't1', '["$flagged","$seen"]', '[]', '[]', 'Hello', 100, 'p1', 0, 1),
                       ('e2', 't2', '[]', '[]', '[]', 'World', 200, 'p2', 0, 1),
                       ('e3', 't3', '["$flagged","$custom"]', '[]', '[]', 'Third', 300, 'p3', 1, 1);
                INSERT INTO email_mailbox VALUES ('e1', 'mb~inbox', 100), ('e2', 'mb~inbox', 200), ('e3', 'mb~inbox', 300);
                INSERT INTO email_body VALUES ('e1', NULL, 'body text', 5);
                INSERT INTO thread VALUES ('t1', '["e1"]', 'Hello', '[]', 100, 0, 0);
                INSERT INTO sync_state VALUES ('Email', 's9');
                INSERT INTO outbox (id, kind, payload, createdAt, attempts, state)
                VALUES ('\(UUID().uuidString)', 'delete', '{"delete":{"emailId":"e2"}}', 1, 0, 'pending');
                """)
        }
        #expect(try await old.read { try Schema.migrator.appliedIdentifiers($0) } == ["v1"])
        try old.close()

        let store = try AccountStore(directory: directory)
        let applied = try await store.database.read { try Schema.migrator.appliedIdentifiers($0) }
        #expect(applied == ["v1", "v2", "v3", "v4"])
        #expect(try await store.emails(inMailbox: "mb~inbox", limit: 10).map(\.id) == ["e3", "e2", "e1"])
        #expect(try await store.body(emailId: "e1")?.text == "body text")
        #expect(try await store.thread(id: "t1")?.subject == "Hello")
        // v4 drops the sync states, so the next pass is a full one.
        #expect(try await store.syncState(for: "Email") == nil)
        #expect(try await store.outbox().count == 1)
        #expect(try await store.mailboxes().map(\.id) == ["mb~inbox"])

        #expect(try await store.emails(withKeyword: .flagged, limit: 10).map(\.id) == ["e3", "e1"])
        #expect(try await store.emails(withKeyword: Keyword(rawValue: "$custom"), limit: 10).map(\.id) == ["e3"])
        #expect(try await store.emails(withoutKeyword: .seen, inMailbox: "mb~inbox", limit: 10).map(\.id) == ["e3", "e2"])
    }
}

@Suite struct KeywordQueryPerformanceTests {
    /// 20,000 emails in 4 mailboxes, every tenth flagged, a third unread.
    @Test func keywordPagesOfALargeCacheAreFast() async throws {
        let store = try AccountStore.inMemory()
        let mailboxes = ["mb~inbox", "mb~sent", "mb~archive", "mb~f~x"]
        for start in stride(from: 0, to: 20_000, by: 2_000) {
            try await store.upsertEmails((start..<start + 2_000).map { index in
                var keywords: Set<Keyword> = []
                if !index.isMultiple(of: 3) { keywords.insert(.seen) }
                if index.isMultiple(of: 10) { keywords.insert(.flagged) }
                return makeEmail(
                    "e\(index)", mailboxes: [mailboxes[index % 4]], received: Date(timeIntervalSince1970: Double(1_700_000_000 + index)),
                    keywords: keywords)
            })
        }
        let clock = ContinuousClock()
        var flagged: [EmailSummary] = []
        let flaggedTime = try await clock.measure {
            flagged = try await store.emails(withKeyword: .flagged, limit: 100)
        }
        var unread: [EmailSummary] = []
        let unreadTime = try await clock.measure {
            unread = try await store.emails(withoutKeyword: .seen, inMailbox: "mb~inbox", limit: 100)
        }
        #expect(flagged.count == 100 && unread.count == 100)
        #expect(flaggedTime < .milliseconds(200), "flagged page took \(flaggedTime)")
        #expect(unreadTime < .milliseconds(200), "unread page took \(unreadTime)")
    }
}
