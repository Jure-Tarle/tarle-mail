import Foundation
import Testing
import TMModel
import TMStore
@testable import TMFeatures

// Measurements of the shared model layer behind plans/01 M3.2 and M4.3 and plans/02 I3.2: a list over 10 000 cached
// mails, and the local search over 50 000. Method and numbers: docs/perf/macos.md and docs/perf/ios.md.
//
// Off by default, because seeding 50 000 mails takes a while. Run them with
//
//     TM_PERF=1 swift test --package-path shared/TarleMailKit --filter Performance            (Debug)
//     TM_PERF=1 swift test --package-path shared/TarleMailKit -c release --filter Performance (Release)
//
// Each test prints `PERF` lines with all samples. Only the local search is held to a budget (100 ms, M4.3); the list
// timings are recorded for the documents, with the 16 ms frame of M3.2 as the yardstick.

private let performanceEnabled = ProcessInfo.processInfo.environment["TM_PERF"] == "1"

private struct Samples {
    var values: [Double] = []

    mutating func add(_ duration: Duration) {
        values.append(Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15)
    }

    var sorted: [Double] { values.sorted() }
    var median: Double { sorted[sorted.count / 2] }
    var p95: Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))] }
    var max: Double { sorted.last ?? 0 }
    var total: Double { values.reduce(0, +) }

    func report(_ name: String, budget: Double? = nil) {
        let limit = budget.map { String(format: " budget=%.0f ms", $0) } ?? ""
        print(String(
            format: "PERF %@ n=%d median=%.2f ms p95=%.2f ms max=%.2f ms total=%.0f ms%@", name, values.count, median, p95, max,
            total, limit))
    }
}

@MainActor
private func measure(_ body: @MainActor () async throws -> Void) async rethrows -> Duration {
    let start = ContinuousClock.now
    try await body()
    return ContinuousClock.now - start
}

private let topics = [
    "quarterly plan", "invoice", "travel booking", "meeting notes", "contract draft", "release schedule", "support ticket",
    "newsletter", "budget review", "hiring", "security alert", "design feedback", "shipping update", "tax documents",
    "conference", "project alpha", "project beta", "receipts", "family photos", "maintenance window",
]

private func summaries(_ range: Range<Int>, mailbox: String, now: Date) -> [EmailSummary] {
    range.map { number in
        let topic = topics[number % topics.count]
        return EmailSummary(
            id: "p\(number)", threadId: "pt\(number / 3)", mailboxIds: [mailbox], keywords: number % 7 == 0 ? [] : [.seen],
            from: [EmailAddress(name: "Sender \(number % 300)", email: "sender\(number % 300)@example.test")],
            to: [EmailAddress(name: "Ada", email: "ada@example.test")],
            subject: "Message number \(number) about \(topic)", receivedAt: now.addingTimeInterval(-Double(number) * 60),
            preview: "Preview of message \(number) on \(topic): " + String(repeating: "lorem ipsum dolor sit amet ", count: 5),
            hasAttachment: number % 11 == 0, size: 4_096)
    }
}

private func fill(_ store: AccountStore, count: Int, mailbox: String, bodies: Int = 0) async throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var written = 0
    while written < count {
        let batch = summaries(written..<min(written + 1_000, count), mailbox: mailbox, now: now)
        try await store.upsertEmails(batch)
        written += batch.count
    }
    for number in stride(from: 0, to: count, by: max(1, count / max(bodies, 1))).prefix(bodies) {
        let text = "Dear reader, message \(number) is about \(topics[number % topics.count]). "
            + String(repeating: "This paragraph is filler text that gives the body a realistic size. ", count: 20)
        try await store.storeBody(EmailBody(emailId: "p\(number)", text: text, html: nil, cc: [], attachments: [], fetchedAt: now))
    }
}

@MainActor
@Suite("Performance", .tags(.performance), .serialized, .enabled(if: performanceEnabled, "set TM_PERF=1 to run the measurements"))
struct PerformanceTests {
    static let listSize = 10_000
    static let searchSize = 50_000
    static let searchBudget = 100.0

    // MARK: List over 10 000 cached mails (M3.2, I3.2)

    /// First page, then every older page, the way the list does while the user scrolls: `loadOlder()` reads the next
    /// 100 rows from the cache and rebuilds the rows. One sample per page.
    @Test func listOfTenThousandMailsLoadsAndPages() async throws {
        let f = try await Fixture.make()
        let seeded = try await measure { try await fill(f.store, count: Self.listSize, mailbox: inboxId) }
        print(String(format: "PERF list seeding %d mails in an in-memory store: %.0f ms", Self.listSize, seeded.milliseconds))

        var load = Samples()
        for _ in 0..<7 {
            let list = MessageListModel(session: f.session, selection: .mailbox(inboxId), pageSize: 100)
            load.add(await measure { await list.reload() })
            #expect(list.rows.count == 100 && list.state == .loaded)
        }
        load.report("list first-page-load cache=\(Self.listSize) page=100")

        let list = MessageListModel(session: f.session, selection: .mailbox(inboxId), pageSize: 100)
        await list.reload()
        var pages = Samples()
        var late = Samples()
        while list.hasMore, list.rows.count < Self.listSize {
            let before = list.rows.count
            let duration = await measure { await list.loadOlder() }
            pages.add(duration)
            if before >= Self.listSize / 2 { late.add(duration) }
            if list.rows.count == before { break }
        }
        #expect(list.rows.count == Self.listSize)
        pages.report("list page-in loadOlder cache=\(Self.listSize) (every page, 1 to 100)")
        late.report("list page-in loadOlder cache=\(Self.listSize) (pages 50 to 100, 5 000 to 10 000 rows)")
        print(String(format: "PERF list scroll-through total=%.0f ms for %d rows", pages.total, Self.listSize))
    }

    /// The store read alone: the keyset window the list asks for (`emails(inMailbox:before:limit:)`), 100 rows from any
    /// depth of the cache. This is what a scroll position costs, independent of rebuilding the rows.
    @Test func windowReadsFromTheStoreStayFlatAtAnyDepth() async throws {
        let store = try AccountStore.inMemory()
        try await fill(store, count: Self.listSize, mailbox: inboxId)
        var window = Samples()
        var cursor: EmailCursor?
        var depth = 0
        while depth < Self.listSize {
            var page: [EmailSummary] = []
            window.add(await measure { page = try! await store.emails(inMailbox: inboxId, before: cursor, limit: 100) })
            guard let last = page.last else { break }
            cursor = EmailCursor(receivedAt: last.receivedAt, id: last.id)
            depth += page.count
        }
        #expect(depth == Self.listSize)
        window.report("store window 100 rows by keyset cursor, cache=\(Self.listSize)")
    }

    // MARK: Local search over 50 000 cached mails (M4.3, budget 100 ms)

    @Test func localSearchOverFiftyThousandMailsStaysUnderTheBudget() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "TarleMailPerf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try AccountStore(directory: directory)
        try await store.upsertMailboxes([mailbox(rootId, name: "jure@example.com"), mailbox(inboxId, role: .inbox)])
        let seeded = try await measure { try await fill(store, count: Self.searchSize, mailbox: inboxId, bodies: 5_000) }
        print(String(format: "PERF search seeding %d mails (5 000 bodies) on disk: %.0f ms", Self.searchSize, seeded.milliseconds))

        // The words of the table: one that every mail has, one of a twentieth, a person, a number and nothing.
        let queries: [(String, expected: Int)] = [
            ("message", 50), ("invoice", 50), ("quarterly plan", 50), ("sender 17", 50), ("number 41729", 1), ("budget rev", 50),
            ("lorem ipsum", 50), ("zzzznomatch", 0), ("filler paragraph realistic", 50),
        ]
        var all = Samples()
        for (query, expected) in queries {
            var samples = Samples()
            var found = 0
            for _ in 0..<7 {
                samples.add(await measure { found = try! await store.search(query, limit: 50).count })
            }
            #expect(found == expected, "\"\(query)\" found \(found)")
            samples.report("store.search \"\(query)\" limit=50 cache=\(Self.searchSize)", budget: Self.searchBudget)
            all.values += samples.values
            #expect(samples.median < Self.searchBudget, "\"\(query)\": median \(samples.median) ms")
        }
        all.report("store.search all queries cache=\(Self.searchSize)", budget: Self.searchBudget)
    }

    /// The user's path: parse the typed text, search the index, filter the candidates (`SearchModel.queryChanged()`).
    @Test func typingASearchShowsLocalHitsUnderTheBudget() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "TarleMailPerf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try AccountStore(directory: directory)
        try await store.upsertMailboxes([mailbox(rootId, name: "jure@example.com"), mailbox(inboxId, role: .inbox)])
        try await fill(store, count: Self.searchSize, mailbox: inboxId, bodies: 5_000)
        let f = try await Fixture.make(seeded: false)
        let session = AccountSession(
            account: f.session.account, credential: credential(kind: .device, scopes: ["jmap"]),
            services: Fixture.services(
                store: store, service: f.service, backend: f.backend, http: f.http, permissions: f.permissions, clock: f.clock))

        for text in ["invoice", "from:sender21 invoice", "subject:quarterly is:unread", "has:attachment budget"] {
            var samples = Samples()
            var count = 0
            for _ in 0..<7 {
                let search = SearchModel(session: session)
                search.queryText = text
                samples.add(await measure { await search.queryChanged() })
                count = search.results.count
            }
            #expect(count > 0, "\"\(text)\" found nothing")
            samples.report("SearchModel.queryChanged \"\(text)\" cache=\(Self.searchSize)", budget: Self.searchBudget)
            #expect(samples.median < Self.searchBudget, "\"\(text)\": median \(samples.median) ms")
        }
    }
}

extension Duration {
    fileprivate var milliseconds: Double { Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15 }
}

extension Tag {
    @Tag static var performance: Self
}
