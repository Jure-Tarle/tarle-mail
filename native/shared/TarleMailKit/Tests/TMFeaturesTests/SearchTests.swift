import Foundation
import Testing
import TMJMAP
import TMModel
@testable import TMFeatures

private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

private func parse(_ text: String) -> SearchQuery { SearchQuery.parse(text, calendar: utc) }

private func day(_ year: Int, _ month: Int, _ dayOfMonth: Int) -> Date {
    utc.date(from: DateComponents(year: year, month: month, day: dayOfMonth))!
}

// MARK: Parser

struct SearchQueryParserTests {
    typealias Term = SearchQuery.Term

    @Test(arguments: [
        ("invoice", [Term(text: "invoice")]),
        ("annual report", [Term(text: "annual"), Term(text: "report")]),
        (#""exact phrase""#, [Term(text: "exact phrase", isPhrase: true)]),
        ("-spam", [Term(text: "spam", isExcluded: true)]),
        (#"-"bad phrase""#, [Term(text: "bad phrase", isPhrase: true, isExcluded: true)]),
        ("e-mail", [Term(text: "e-mail")]),
        ("Grüße", [Term(text: "Grüße")]),
        ("http://example.com", [Term(text: "http://example.com")]),
        ("foo:bar", [Term(text: "foo:bar")]),
        (#""unclosed phrase"#, [Term(text: "unclosed phrase", isPhrase: true)]),
    ])
    func wordsAndPhrases(input: String, expected: [Term]) {
        #expect(parse(input).terms == expected)
    }

    @Test(arguments: [
        ("from:bob", [Term(field: .from, text: "bob")]),
        ("FROM:Bob", [Term(field: .from, text: "Bob")]),
        (#"from:"Bob Smith""#, [Term(field: .from, text: "Bob Smith", isPhrase: true)]),
        ("to:alice@example.com", [Term(field: .to, text: "alice@example.com")]),
        ("subject:report", [Term(field: .subject, text: "report")]),
        (#"subject:"q4 report""#, [Term(field: .subject, text: "q4 report", isPhrase: true)]),
        ("-from:news", [Term(field: .from, text: "news", isExcluded: true)]),
        ("-subject:newsletter", [Term(field: .subject, text: "newsletter", isExcluded: true)]),
    ])
    func fieldTerms(input: String, expected: [Term]) {
        let query = parse(input)
        #expect(query.terms == expected)
        #expect(query.issues.isEmpty)
    }

    @Test(arguments: [
        ("has:attachment", true), ("-has:attachment", false), ("HAS:Attachment", true),
    ])
    func hasAttachment(input: String, expected: Bool) {
        #expect(parse(input).hasAttachment == expected)
    }

    @Test(arguments: [
        ("is:unread", true), ("is:read", false), ("-is:unread", false), ("-is:read", true),
    ])
    func unreadAndRead(input: String, expected: Bool) {
        #expect(parse(input).isUnread == expected)
    }

    @Test(arguments: [("is:starred", true), ("-is:starred", false), ("is:flagged", true)])
    func starred(input: String, expected: Bool) {
        #expect(parse(input).isStarred == expected)
    }

    @Test func absoluteDates() {
        let query = parse("after:2024-03-01 before:2024/04/15")
        #expect(query.after == day(2024, 3, 1))
        #expect(query.before == day(2024, 4, 15))
    }

    @Test(arguments: [
        ("newer:7d", 7, RelativeAge.Unit.day), ("newer:12h", 12, .hour), ("newer:2w", 2, .week),
        ("newer:3m", 3, .month), ("newer:1y", 1, .year),
    ])
    func newerThan(input: String, value: Int, unit: RelativeAge.Unit) {
        #expect(parse(input).newer == RelativeAge(value: value, unit: unit))
        #expect(parse(input.replacingOccurrences(of: "newer", with: "older")).older == RelativeAge(value: value, unit: unit))
    }

    @Test(arguments: [
        "has:foo", "is:weird", "after:soon", "after:2024-13-45", "before:2024-02-30", "newer:xyz", "newer:0d", "older:-3d",
        "-after:2024-01-01", "from:",
    ])
    func unusableValuesAreReportedAndDropped(input: String) {
        let query = parse(input)
        #expect(query.issues.count == 1)
        #expect(query.isEmpty)
    }

    @Test func everythingTogether() {
        let query = parse(#"from:bob "annual report" -draft is:unread has:attachment after:2024-01-01 newer:30d"#)
        #expect(query.terms == [
            .init(field: .from, text: "bob"), .init(text: "annual report", isPhrase: true),
            .init(text: "draft", isExcluded: true),
        ])
        #expect(query.isUnread == true && query.hasAttachment == true)
        #expect(query.after == day(2024, 1, 1) && query.newer == RelativeAge(value: 30, unit: .day))
        #expect(query.issues.isEmpty && !query.isEmpty)
        #expect(query.indexText == "bob annual report")
    }

    @Test func emptyInput() {
        #expect(parse("").isEmpty && parse("   \n ").isEmpty)
    }

    @Test func relativeAgesCountBackFromNow() {
        let now = day(2024, 6, 15)
        #expect(RelativeAge(value: 7, unit: .day).date(before: now, calendar: utc) == day(2024, 6, 8))
        #expect(RelativeAge(value: 2, unit: .week).date(before: now, calendar: utc) == day(2024, 6, 1))
        #expect(RelativeAge(value: 1, unit: .month).date(before: now, calendar: utc) == day(2024, 5, 15))
        #expect(RelativeAge(value: 1, unit: .year).date(before: now, calendar: utc) == day(2023, 6, 15))
        #expect(RelativeAge(value: 6, unit: .hour).date(before: now, calendar: utc) == now.addingTimeInterval(-6 * 3600))
    }

    @Test func dateBoundsCombineAbsoluteAndRelative() {
        let now = day(2024, 6, 15)
        let query = parse("after:2024-06-01 newer:7d before:2024-06-20 older:1d")
        #expect(query.earliest(now: now, calendar: utc) == day(2024, 6, 8))
        #expect(query.latest(now: now, calendar: utc) == day(2024, 6, 14))
    }

    // MARK: Server filter

    @Test func filterTranslatesEveryPart() throws {
        let now = day(2024, 6, 15)
        let query = parse(#"from:bob subject:"q4 report" invoice -draft has:attachment is:unread is:starred after:2024-06-01 before:2024-06-10"#)
        let filter = try #require(query.jmapFilter(scope: .mailbox(inboxId), now: now, calendar: utc))
        let all = conditions(of: filter)
        func has(_ matches: (EmailFilterCondition) -> Bool, negated: Bool = false) -> Bool {
            all.contains { matches($0.condition) && $0.negated == negated }
        }
        #expect(has { $0.from == "bob" })
        #expect(has { $0.subject == "q4 report" })
        #expect(has { $0.text == "invoice" })
        #expect(has({ $0.text == "draft" }, negated: true))
        #expect(has { $0.hasAttachment == true })
        #expect(has { $0.notKeyword == .seen })
        #expect(has { $0.hasKeyword == .flagged })
        #expect(has { $0.after == day(2024, 6, 1) })
        #expect(has { $0.before == day(2024, 6, 10) })
        #expect(has { $0.inMailbox == MailboxRef(encoded: inboxId) })
    }

    @Test func readAndUnstarredInvertTheKeywords() throws {
        let filter = try #require(parse("is:read -is:starred -has:attachment").jmapFilter(scope: .allMailboxes))
        let all = conditions(of: filter).map(\.condition)
        #expect(all.contains { $0.hasKeyword == .seen } && all.contains { $0.notKeyword == .flagged })
        #expect(all.contains { $0.hasAttachment == false })
        #expect(!all.contains { $0.inMailbox != nil })
    }

    @Test func nothingToAskTheServerForAnEmptyQuery() {
        #expect(parse("").jmapFilter(scope: .allMailboxes) == nil)
        #expect(parse("").jmapFilter(scope: .mailbox(inboxId)) != nil)
    }

    // MARK: Local matching

    @Test func localMatchingChecksFieldsFlagsAndDates() {
        let now = day(2024, 6, 15)
        var mail = email("a", at: 0, subject: "Annual Report", from: "bob@example.com")
        mail.receivedAt = day(2024, 6, 10)
        mail.hasAttachment = true
        func matches(_ text: String) -> Bool { parse(text).matches(mail, now: now, calendar: utc) }

        #expect(matches("from:BOB") && matches("subject:report") && matches("to:jure"))
        #expect(!matches("from:alice") && !matches("-from:bob"))
        #expect(matches("has:attachment is:unread") && !matches("is:read") && !matches("is:starred"))
        #expect(matches("newer:7d") && !matches("newer:2d") && matches("older:3d") && !matches("older:7d"))
        #expect(matches("after:2024-06-01") && !matches("after:2024-06-11") && matches("before:2024-06-11"))
        #expect(matches("-annual") == false && matches("-invoice"))
        // Plain words are the index's business.
        #expect(matches("anything-at-all"))
    }
}

// MARK: Model

@MainActor
struct SearchModelTests {
    private func seed(_ f: Fixture) async throws {
        try await f.store.upsertEmails([
            email("r1", at: 100, subject: "Quarterly report", from: "bob@example.com"),
            email("r2", at: 90, keywords: [.seen], subject: "Report draft", from: "alice@example.com", hasAttachment: true),
            email("m1", at: 80, keywords: [.seen, .flagged], subject: "Lunch", from: "bob@example.com"),
            email("sh", in: sharedInbox, at: 70, subject: "Team report", from: "team@example.com"),
        ])
    }

    private func model(_ f: Fixture, scope: SearchScope = .allMailboxes, recents: any RecentSearchStore = InMemoryRecentSearchStore())
        -> SearchModel
    {
        SearchModel(session: f.session, scope: scope, recents: recents, calendar: utc, now: f.clock.closure)
    }

    @Test func typingShowsLocalMatchesAtOnce() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let search = model(f)
        search.queryText = "repo"
        await search.queryChanged()
        #expect(search.results.map(\.id) == ["r1", "r2", "sh"])
        #expect(search.state == .results && search.serverState == .notAsked)
        #expect(f.backend.filters.isEmpty)
    }

    @Test func fieldsAndFlagsNarrowTheLocalMatches() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let search = model(f)
        search.queryText = "report from:bob"
        await search.queryChanged()
        #expect(search.results.map(\.id) == ["r1"])
        search.queryText = "report is:read"
        await search.queryChanged()
        #expect(search.results.map(\.id) == ["r2"])
        search.queryText = "report has:attachment"
        await search.queryChanged()
        #expect(search.results.map(\.id) == ["r2"])
        search.queryText = "report -draft"
        await search.queryChanged()
        #expect(search.results.map(\.id) == ["r1", "sh"])
    }

    @Test func queriesWithoutWordsScanTheCache() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let search = model(f)
        search.queryText = "is:starred"
        await search.queryChanged()
        #expect(search.results.map(\.id) == ["m1"])
        search.queryText = "from:bob"
        await search.queryChanged()
        #expect(search.results.map(\.id) == ["r1", "m1"])
    }

    @Test func scopeLimitsTheLocalSearchAndTheServerFilter() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let search = model(f, scope: .mailbox(sharedInbox))
        search.queryText = "report"
        await search.submit()
        #expect(search.results.map(\.id) == ["sh"])
        let filter = try #require(f.backend.filters.first)
        #expect(conditions(of: filter).contains { $0.condition.inMailbox == MailboxRef(encoded: sharedInbox) })
    }

    @Test func nothingFoundIsEmptyAndClearedTextIsIdle() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let search = model(f)
        search.queryText = "zebra"
        await search.queryChanged()
        #expect(search.state == .empty && search.results.isEmpty)
        search.queryText = ""
        await search.queryChanged()
        #expect(search.state == .idle)
    }

    // MARK: Server half

    @Test func serverMatchesAreMergedNewestFirst() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        var cachedElsewhere = email("r2", at: 90, keywords: [.seen], subject: "Report draft")
        cachedElsewhere.keywords = []
        f.backend.setSearch([email("old", in: archiveId, at: 5, subject: "Old report"), cachedElsewhere, email("mid", at: 95, subject: "Report from server")])
        let search = model(f)
        search.queryText = "report"
        await search.submit()
        // The cached copy of r2 wins (it carries `$seen`), the server adds the ones the cache lacks.
        #expect(search.results.map(\.id) == ["r1", "mid", "r2", "sh", "old"])
        #expect(search.results.first { $0.id == "r2" }?.keywords == [.seen])
        #expect(search.serverState == .done && search.state == .results)
        let all = conditions(of: try #require(f.backend.filters.first))
        #expect(all.contains { $0.condition.text == "report" })
    }

    @Test func serverOnlyFindsAreShownWhenTheCacheHasNothing() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.backend.setSearch([email("far", at: 1, subject: "Ancient report")])
        let search = model(f)
        search.queryText = "ancient"
        await search.submit()
        #expect(search.results.map(\.id) == ["far"] && search.state == .results)
    }

    @Test func offlineServerKeepsTheLocalResults() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setSearch([], error: JMAPError.http(.transport(.notConnectedToInternet)))
        let search = model(f)
        search.queryText = "report"
        await search.submit()
        #expect(search.results.count == 3 && search.state == .results)
        #expect(search.serverState == .unavailable(.offline))
    }

    @Test func nothingLocalAndOfflineIsAFailure() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.backend.setSearch([], error: JMAPError.http(.transport(.notConnectedToInternet)))
        let search = model(f)
        search.queryText = "zebra"
        await search.submit()
        #expect(search.state == .failed(.offline))
        f.backend.setSearch([], error: JMAPError.http(.forbidden(body: Data())))
        await search.submit()
        #expect(search.state == .failed(.forbidden))
    }

    @Test func serverNothingFoundIsEmpty() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let search = model(f)
        search.queryText = "zebra"
        await search.submit()
        #expect(search.state == .empty && search.serverState == .done)
    }

    // MARK: Recent searches

    @Test func submittedSearchesAreRemembered() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let store = InMemoryRecentSearchStore(["old"])
        let search = model(f, recents: store)
        #expect(search.recentSearches == ["old"])
        for text in ["one", "two", "ONE", "  ", "from:bob"] {
            search.queryText = text
            await search.submit()
        }
        #expect(search.recentSearches == ["from:bob", "ONE", "two", "old"])
        #expect(store.load() == search.recentSearches)

        search.removeRecent("two")
        #expect(search.recentSearches == ["from:bob", "ONE", "old"] && store.load() == search.recentSearches)
        search.clearRecents()
        #expect(search.recentSearches.isEmpty && store.load().isEmpty)
    }

    @Test func onlyTenRecentSearchesAreKept() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let search = model(f)
        for index in 0..<14 {
            search.queryText = "word\(index)"
            await search.submit()
        }
        #expect(search.recentSearches.count == SearchModel.maxRecentSearches)
        #expect(search.recentSearches.first == "word13")
    }

    @Test func typingDoesNotRecordASearch() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let search = model(f)
        search.queryText = "report"
        await search.queryChanged()
        #expect(search.recentSearches.isEmpty)
        search.clear()
        #expect(search.queryText.isEmpty && search.state == .idle && search.results.isEmpty)
    }
}
