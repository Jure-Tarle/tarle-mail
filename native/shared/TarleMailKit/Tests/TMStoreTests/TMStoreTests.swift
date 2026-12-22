import Foundation
import GRDB
import Testing
import TMModel

@testable import TMStore

func makeTempDirectory() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "tmstore-\(UUID().uuidString)", directoryHint: .isDirectory)
}

func makeEmail(
    _ id: String, mailboxes: Set<String> = ["mb~inbox"], received: Date = Date(timeIntervalSince1970: 1_700_000_000),
    subject: String? = nil, from: [EmailAddress] = [], preview: String = "", keywords: Set<Keyword> = []
) -> EmailSummary {
    EmailSummary(
        id: id, threadId: "t-\(id)", mailboxIds: mailboxes, keywords: keywords, from: from, to: [], subject: subject,
        receivedAt: received, preview: preview)
}

func makeMailbox(_ id: String, role: SystemRole? = nil, sortOrder: Int = 0) -> Mailbox {
    Mailbox(
        id: id, name: id, role: role, sortOrder: sortOrder, totalEmails: 0, unreadEmails: 0,
        myRights: MailboxRights(
            mayReadItems: true, mayAddItems: true, mayRemoveItems: true, maySetSeen: true, maySetKeywords: true,
            mayCreateChild: false, mayRename: false, mayDelete: false, maySubmit: true))
}

@Suite struct MigrationTests {
    @Test func emptyDatabaseMigratesToCurrentVersion() async throws {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try AccountStore(directory: directory)

        let (objects, applied) = try await store.database.read { db in
            (
                try Row.fetchAll(db, sql: "SELECT type, name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'")
                    .map { "\($0["type"] as String):\($0["name"] as String)" },
                try Schema.migrator.appliedIdentifiers(db)
            )
        }
        #expect(applied == ["v1", "v2", "v3", "v4"])
        for table in [
            "mailbox", "email", "email_mailbox", "email_body", "attachment_meta", "thread", "identity", "sync_state",
            "outbox", "email_fts", "email_keyword",
        ] {
            #expect(objects.contains("table:\(table)"), "missing table \(table)")
        }
        let ftsSQL = try await store.database.read { db in
            try String.fetchOne(db, sql: "SELECT sql FROM sqlite_master WHERE name = 'email_fts'") ?? ""
        }
        #expect(ftsSQL.contains("unicode61 remove_diacritics 2"))
    }

    @Test func reopeningKeepsDataAndDoesNotRemigrate() async throws {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try AccountStore(directory: directory)
        try await first.setSyncState("s1", for: "Email")
        try first.database.close()

        let second = try AccountStore(directory: directory)
        #expect(try await second.syncState(for: "Email") == "s1")
    }
}

@Suite struct SearchTests {
    let store = try! AccountStore.inMemory()

    @Test func findsUmlautsAndSharpSAcrossSpellings() async throws {
        try await store.upsertEmails([
            makeEmail("1", subject: "Herzliche Grüße aus Köln"),
            makeEmail("2", subject: "Quarterly report"),
        ])
        for query in ["grusse", "Grü", "GRÜSSE", "grüße", "Gru", "herz grüße", "koln"] {
            let ids = try await store.search(query).map(\.id)
            #expect(ids == ["1"], "query \(query): \(ids)")
        }
        #expect(try await store.search("grusse report").isEmpty)
        #expect(try await store.search("   ").isEmpty)
        #expect(try await store.search("\"*(").isEmpty)
    }

    @Test func findsSenderByPrefixOfNameOrAddress() async throws {
        try await store.upsertEmails([
            makeEmail("1", from: [EmailAddress(name: "Anna Müller", email: "anna.mueller@example.com")]),
            makeEmail("2", from: [EmailAddress(email: "bob@other.org")]),
        ])
        #expect(try await store.search("mül").map(\.id) == ["1"])
        #expect(try await store.search("anna.mue").map(\.id) == ["1"])
        #expect(try await store.search("bo").map(\.id) == ["2"])
        #expect(try await store.search("example.c").map(\.id) == ["1"])
    }

    @Test func findsBodyTextAndFollowsUpdatesAndDeletes() async throws {
        try await store.upsertEmails([makeEmail("1", subject: "Hello")])
        #expect(try await store.search("rechnung").isEmpty)

        try await store.storeBody(EmailBody(emailId: "1", text: "Die Rechnung liegt an", fetchedAt: Date()))
        #expect(try await store.search("rechn").map(\.id) == ["1"])

        try await store.upsertEmails([makeEmail("1", subject: "Changed")])
        #expect(try await store.search("hello").isEmpty)
        #expect(try await store.search("rechnung").map(\.id) == ["1"], "body survives a header update")

        try await store.deleteEmails(ids: ["1"])
        #expect(try await store.search("rechnung").isEmpty)
        let ftsRows = try await store.database.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM email_fts") }
        #expect(ftsRows == 0)
    }

    @Test func ordersNewestFirstAndHonoursLimit() async throws {
        try await store.upsertEmails((1...5).map {
            makeEmail("\($0)", received: Date(timeIntervalSince1970: Double($0)), subject: "Gruss")
        })
        #expect(try await store.search("gruss", limit: 3).map(\.id) == ["5", "4", "3"])
    }
}

@Suite struct EmailStoreTests {
    let store = try! AccountStore.inMemory()

    @Test func emailRoundTripsAllFields() async throws {
        let email = EmailSummary(
            id: "e1", threadId: "t1", mailboxIds: ["mb~inbox", "mb~f~x"], keywords: [.seen, .flagged, Keyword(rawValue: "$custom")],
            from: [EmailAddress(name: "Anna", email: "a@x.org")], to: [EmailAddress(email: "b@y.org")], subject: "Hi",
            receivedAt: Date(timeIntervalSince1970: 1_700_000_000.25), sentAt: Date(timeIntervalSince1970: 1_699_999_000),
            preview: "Preview", hasAttachment: true, size: 1234)
        try await store.upsertEmails([email])
        #expect(try await store.email(id: "e1") == email)
        #expect(try await store.email(id: "missing") == nil)

        var moved = email
        moved.mailboxIds = ["mb~archive"]
        moved.keywords = []
        try await store.upsertEmails([moved])
        #expect(try await store.email(id: "e1") == moved)
        #expect(try await store.emails(inMailbox: "mb~inbox", limit: 10).isEmpty)
    }

    @Test func pagesNewestFirstByOffsetAndCursor() async throws {
        // Two emails share a timestamp to exercise the id tie-break.
        var emails = (1...6).map { makeEmail("m\($0)", received: Date(timeIntervalSince1970: Double($0 / 2 * 100))) }
        emails.append(makeEmail("other", mailboxes: ["mb~sent"]))
        try await store.upsertEmails(emails)

        let all = try await store.emails(inMailbox: "mb~inbox", limit: 100)
        #expect(all.map(\.id) == ["m6", "m5", "m4", "m3", "m2", "m1"])

        #expect(try await store.emails(inMailbox: "mb~inbox", limit: 2, offset: 2).map(\.id) == ["m4", "m3"])

        var cursor: EmailCursor?
        var seen: [String] = []
        while true {
            let page = try await store.emails(inMailbox: "mb~inbox", before: cursor, limit: 2)
            if page.isEmpty { break }
            seen += page.map(\.id)
            cursor = EmailCursor(page[page.count - 1])
        }
        #expect(seen == all.map(\.id))
    }

    @Test func bodyAndAttachmentsRoundTrip() async throws {
        try await store.upsertEmails([makeEmail("e1")])
        let body = EmailBody(
            emailId: "e1", text: "plain", html: "<p>plain</p>", cc: [EmailAddress(name: "C", email: "c@x.org")],
            attachments: [
                Attachment(blobId: BlobRef(kind: .attachment, id: "a1"), name: "a.pdf", type: "application/pdf", size: 10),
                Attachment(blobId: BlobRef(kind: .attachment, id: "a2"), type: "image/png", size: 5, cid: "c1", isInline: true),
            ],
            fetchedAt: Date(timeIntervalSince1970: 1_700_000_100))
        try await store.storeBody(body)
        #expect(try await store.body(emailId: "e1") == body)
        #expect(try await store.body(emailId: "nope") == nil)

        try await store.deleteEmails(ids: ["e1"])
        #expect(try await store.body(emailId: "e1") == nil)
        let leftovers = try await store.database.read {
            try Int.fetchOne($0, sql: "SELECT (SELECT count(*) FROM attachment_meta) + (SELECT count(*) FROM email_mailbox)")
        }
        #expect(leftovers == 0)
    }

    @Test func deletingMailboxKeepsEmailsHeldElsewhere() async throws {
        try await store.upsertMailboxes([makeMailbox("mb~inbox", role: .inbox), makeMailbox("mb~f~x")])
        try await store.upsertEmails([
            makeEmail("only", mailboxes: ["mb~f~x"]), makeEmail("both", mailboxes: ["mb~inbox", "mb~f~x"]),
        ])
        try await store.deleteMailboxes(ids: ["mb~f~x"])
        #expect(try await store.email(id: "only") == nil)
        #expect(try await store.email(id: "both")?.mailboxIds == ["mb~inbox"])
        #expect(try await store.mailboxes().map(\.id) == ["mb~inbox"])
        #expect(try await store.search("only").isEmpty)
    }

    @Test func mailboxesThreadsIdentitiesAndSyncStateRoundTrip() async throws {
        let inbox = makeMailbox("mb~inbox", role: .inbox, sortOrder: 1)
        let sent = makeMailbox("mb~sent", role: .sent, sortOrder: 0)
        try await store.upsertMailboxes([inbox, sent])
        #expect(try await store.mailboxes() == [sent, inbox])

        let thread = ThreadSummary(
            id: "t1", emailIds: ["e2", "e1"], subject: "S", participants: [EmailAddress(email: "a@x.org")],
            latestReceivedAt: Date(timeIntervalSince1970: 42), unreadCount: 1, hasAttachment: true)
        try await store.upsertThreads([thread])
        #expect(try await store.thread(id: "t1") == thread)
        try await store.deleteThreads(ids: ["t1"])
        #expect(try await store.thread(id: "t1") == nil)

        let identity = Identity(
            id: IdentityID(mailboxId: "mb", address: "A@x.org"), name: "A", email: "a@x.org",
            replyTo: [EmailAddress(email: "r@x.org")], textSignature: "-- A")
        try await store.upsertIdentities([identity])
        #expect(try await store.identities() == [identity])
        try await store.deleteIdentities(ids: [identity.id])
        #expect(try await store.identities().isEmpty)

        #expect(try await store.syncState(for: "Email") == nil)
        try await store.setSyncState("a", for: "Email")
        try await store.setSyncState("b", for: "Email")
        #expect(try await store.syncState(for: "Email") == "b")
        try await store.setSyncState(nil, for: "Email")
        #expect(try await store.syncState(for: "Email") == nil)
    }
}

@Suite struct DestroyTests {
    @Test func destroyLeavesNoFileOfTheAccount() async throws {
        let directory = makeTempDirectory()
        let store = try AccountStore(directory: directory)
        try await store.upsertEmails([makeEmail("1", subject: "x")])
        let before = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(before.contains(AccountStore.databaseFileName))

        try store.destroy()
        let after = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        #expect(after.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func destroyKeepsForeignFilesInTheDirectory() async throws {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try AccountStore(directory: directory)
        let foreign = directory.appending(path: "other.txt")
        try Data("x".utf8).write(to: foreign)

        try store.destroy()
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["other.txt"])
    }
}

@Suite struct RetentionTests {
    let store = try! AccountStore.inMemory()
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    @Test func platformDefaults() {
        #expect(RetentionPolicy.macOS == RetentionPolicy(keepDays: 90, maxCount: 5_000))
        #expect(RetentionPolicy.iOS == RetentionPolicy(keepDays: 30, maxCount: 2_000))
    }

    @Test func keepsNewestMaxCount() async throws {
        try await store.upsertEmails((1...10).map { makeEmail("e\($0)", received: daysAgo(Double(11 - $0))) })
        let removed = try await store.prune(mailboxId: "mb~inbox", keepDays: 90, maxCount: 4, now: now)
        #expect(removed == 6)
        #expect(try await store.emails(inMailbox: "mb~inbox", limit: 100).map(\.id) == ["e10", "e9", "e8", "e7"])
        #expect(try await store.email(id: "e1") == nil)
    }

    @Test func dropsEmailsOlderThanKeepDays() async throws {
        try await store.upsertEmails([
            makeEmail("fresh", received: daysAgo(1)), makeEmail("edge", received: daysAgo(30)),
            makeEmail("old", received: daysAgo(31)), makeEmail("ancient", received: daysAgo(400)),
        ])
        try await store.storeBody(EmailBody(emailId: "old", text: "oldtext", fetchedAt: now))
        try await store.prune(mailboxId: "mb~inbox", keepDays: 30, maxCount: 100, keepNewest: 0, now: now)
        #expect(try await store.emails(inMailbox: "mb~inbox", limit: 100).map(\.id) == ["fresh", "edge"])
        #expect(try await store.search("oldtext").isEmpty)
        #expect(try await store.body(emailId: "old") == nil)
    }

    /// A folder whose mail is all old was emptied while it was open; the first page stays, whatever its age.
    @Test func keepsTheNewestPageOfAFolderWithOnlyOldMail() async throws {
        try await store.upsertEmails((0..<120).map { makeEmail("e\($0)", received: daysAgo(100 + Double($0))) })
        let removed = try await store.prune(mailboxId: "mb~inbox", keepDays: 30, maxCount: 2_000, now: now)
        #expect(removed == 20)
        #expect(try await store.emails(inMailbox: "mb~inbox", limit: 200).map(\.id) == (0..<100).map { "e\($0)" })
    }

    @Test func thePageFloorDoesNotRaiseTheCountLimit() async throws {
        try await store.upsertEmails((0..<10).map { makeEmail("e\($0)", received: daysAgo(100 + Double($0))) })
        try await store.prune(mailboxId: "mb~inbox", keepDays: 30, maxCount: 4, now: now)
        #expect(try await store.emails(inMailbox: "mb~inbox", limit: 200).count == 4)
    }

    @Test func leavesOtherMailboxesAndSharedEmailsAlone() async throws {
        try await store.upsertEmails([
            makeEmail("old-inbox", received: daysAgo(100)),
            makeEmail("old-shared", mailboxes: ["mb~inbox", "mb~sent"], received: daysAgo(100)),
            makeEmail("old-sent", mailboxes: ["mb~sent"], received: daysAgo(100)),
        ])
        try await store.prune(mailboxId: "mb~inbox", keepDays: 30, maxCount: 100, keepNewest: 0, now: now)
        #expect(try await store.email(id: "old-inbox") == nil)
        #expect(try await store.email(id: "old-shared")?.mailboxIds == ["mb~sent"])
        #expect(try await store.email(id: "old-sent") != nil)
    }
}

@Suite struct OutboxTests {
    let store = try! AccountStore.inMemory()

    @Test func roundTripPreservesOrderAndPayload() async throws {
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        let draft = Draft(
            to: [EmailAddress(email: "a@x.org")], subject: "S", textBody: "B", messageId: "m1@tarle", updatedAt: created)
        let items = [
            OutboxItem(payload: .setKeywords(emailId: "e1", add: [.seen], remove: [.flagged]), createdAt: created),
            OutboxItem(payload: .move(emailId: "e2", from: "mb~inbox", to: "mb~trash"), createdAt: created),
            OutboxItem(payload: .delete(emailId: "e3"), createdAt: created.addingTimeInterval(-10)),
            OutboxItem(payload: .saveDraft(draft), createdAt: created.addingTimeInterval(5)),
            OutboxItem(payload: .send(draft, sendAfter: created.addingTimeInterval(10)), createdAt: created.addingTimeInterval(5)),
        ]
        for item in items { try await store.enqueue(item) }

        let listed = try await store.outbox()
        // Sorted by createdAt, ties in insertion order.
        #expect(listed.map(\.item) == [items[2], items[0], items[1], items[3], items[4]])
        #expect(listed.allSatisfy { $0.lastError == nil })
        #expect(listed.map(\.item.kind) == [.delete, .setKeywords, .move, .saveDraft, .send])
    }

    @Test func updateKeepsPositionAndStoresError() async throws {
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        var first = OutboxItem(payload: .delete(emailId: "e1"), createdAt: created)
        let second = OutboxItem(payload: .delete(emailId: "e2"), createdAt: created.addingTimeInterval(1))
        try await store.enqueue(first)
        try await store.enqueue(second)

        first.attempts = 2
        first.state = .failed
        #expect(try await store.updateOutbox(first, lastError: "HTTP 500"))
        let listed = try await store.outbox()
        #expect(listed.map(\.id) == [first.id, second.id])
        #expect(listed[0].item == first)
        #expect(listed[0].lastError == "HTTP 500")
        #expect(try await store.outbox(states: [.pending]).map(\.id) == [second.id])

        try await store.deleteOutbox(id: first.id)
        #expect(try await store.outbox().map(\.id) == [second.id])
        #expect(try await store.updateOutbox(first) == false)
    }

    @Test func survivesReopen() async throws {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = OutboxItem(payload: .delete(emailId: "e1"), createdAt: Date(timeIntervalSince1970: 1))
        let first = try AccountStore(directory: directory)
        try await first.enqueue(item)
        try first.database.close()

        #expect(try await AccountStore(directory: directory).outbox().map(\.item) == [item])
    }
}
