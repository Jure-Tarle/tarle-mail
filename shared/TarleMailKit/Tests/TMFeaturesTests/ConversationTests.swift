import Foundation
import Testing
import TMJMAP
import TMModel
import TMNetworking
import TMStore
@testable import TMFeatures

private func threaded(_ id: String, in mailboxId: String = inboxId, at seconds: Double, thread: String, keywords: Set<Keyword> = [.seen]) -> EmailSummary {
    var message = email(id, in: mailboxId, at: seconds, keywords: keywords)
    message.threadId = thread
    return message
}

@MainActor
struct ConversationTests {
    /// Thread `tA`: a1 (oldest), a2 and a3 in the inbox and a sent reply s1 in between; `tB` is a lone message.
    private func seed(_ f: Fixture) async throws {
        let messages = [
            threaded("a1", at: 10, thread: "tA"), threaded("s1", in: sentId, at: 20, thread: "tA"),
            threaded("a2", at: 30, thread: "tA"), threaded("a3", at: 40, thread: "tA", keywords: []),
            threaded("b1", at: 35, thread: "tB"),
        ]
        try await f.store.upsertEmails(messages)
        try await f.store.upsertThreads([
            ThreadSummary(id: "tA", emailIds: ["a1", "s1", "a2", "a3"], latestReceivedAt: baseDate, unreadCount: 1),
            ThreadSummary(id: "tB", emailIds: ["b1"], latestReceivedAt: baseDate),
        ])
    }

    private func reader(_ f: Fixture) -> ReaderModel {
        ReaderModel(session: f.session, markReadPolicy: .never, sleep: instantSleep)
    }

    private func seedBodies(_ f: Fixture, ids: [String]) {
        for id in ids {
            f.backend.setDetail(detail(threaded(id, at: 1, thread: "tA"), text: "Body of \(id)"))
        }
    }

    // MARK: Grouping

    @Test func groupedListShowsOneRowPerThreadWithItsSize() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let list = MessageListModel(session: f.session, selection: .mailbox(inboxId))
        await list.reload()
        #expect(list.rows.map(\.id) == ["a3", "b1", "a2", "a1"])
        #expect(list.rows.allSatisfy { $0.threadCount == 1 })

        await list.setGroupsConversations(true)
        #expect(list.groupsConversations)
        #expect(list.rows.map(\.id) == ["a3", "b1"])
        // The sent reply is in the thread, not in the inbox: the badge counts the whole conversation.
        #expect(list.rows.map(\.threadCount) == [4, 1])

        await list.setGroupsConversations(false)
        #expect(list.rows.map(\.id) == ["a3", "b1", "a2", "a1"])
    }

    @Test func pagingAGroupedListKeepsOneRowPerThreadAcrossPages() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        // Threads of two messages; the first cache page (m5, m4, m3) ends inside thread t1, whose other message is on page two.
        try await f.store.upsertEmails((0..<6).map { threaded("m\($0)", at: Double($0), thread: "t\($0 / 2)") })
        let list = MessageListModel(session: f.session, selection: .mailbox(inboxId), pageSize: 3, groupsConversations: true)
        await list.reload()
        #expect(list.rows.map(\.id) == ["m5", "m3"])
        let first = list.rows
        await list.loadOlder()
        #expect(list.rows.map(\.id) == ["m5", "m3", "m1"])
        #expect(Array(list.rows.prefix(2)) == first)
        await list.reload()
        #expect(list.rows.map(\.id) == ["m5", "m3", "m1"])
    }

    @Test func groupingKeepsTheSelectionOnTheRowOfItsConversation() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let list = MessageListModel(session: f.session, selection: .mailbox(inboxId))
        await list.reload()
        list.selectedIDs = ["a1"]
        await list.setGroupsConversations(true)
        #expect(list.selectedIDs == ["a3"])
    }

    @Test func aThreadWithoutACachedRecordCountsTheMessagesListed() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await f.store.upsertEmails([threaded("a1", at: 10, thread: "tX"), threaded("a2", at: 20, thread: "tX")])
        let list = MessageListModel(session: f.session, selection: .mailbox(inboxId))
        await list.setGroupsConversations(true)
        #expect(list.rows.map(\.id) == ["a2"] && list.rows.first?.threadCount == 2)
    }

    @Test func theNewestMessageOfEachThreadStaysInListOrder() {
        let listed = MessageListModel.newestPerThread([
            threaded("x", at: 3, thread: "t1"), threaded("y", at: 2, thread: "t2"), threaded("z", at: 1, thread: "t1"),
        ])
        #expect(listed.map(\.id) == ["x", "y"])
    }

    // MARK: Conversation reader

    @Test func theConversationListsTheThreadOldestFirstWithOpenedAndNewestExpanded() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        seedBodies(f, ids: ["a1", "s1", "a2", "a3"])
        let conversation = ConversationReaderModel(primary: reader(f))
        await conversation.open(emailId: "a2")

        #expect(conversation.messages.map(\.id) == ["a1", "s1", "a2", "a3"])
        #expect(conversation.isConversation)
        #expect(conversation.expandedIDs == ["a2", "a3"])
        #expect(conversation.activeMessageID == "a2")
        #expect(conversation.reader(for: "a2") === conversation.primary)
        // The expanded sibling is loaded; the collapsed ones are not.
        #expect(conversation.reader(for: "a3").state == .loaded)
        #expect(conversation.reader(for: "a1").state == .idle)
        #expect(f.backend.detailCalls == 1)
    }

    @Test func expandAllPreferenceOpensEveryMessage() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        seedBodies(f, ids: ["a1", "s1", "a2", "a3"])
        let conversation = ConversationReaderModel(primary: reader(f), expandsAll: true)
        await conversation.open(emailId: "a3")
        #expect(conversation.isFullyExpanded)
        #expect(conversation.reader(for: "a1").rendered?.html.contains("Body of a1") == true)
    }

    @Test func expandingAndCollapsingChangeTheStateAndTheActiveMessage() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        seedBodies(f, ids: ["a1", "s1", "a2", "a3"])
        let conversation = ConversationReaderModel(primary: reader(f))
        await conversation.open(emailId: "a3")
        #expect(conversation.expandedIDs == ["a3"])

        await conversation.toggle("a1")
        #expect(conversation.isExpanded("a1") && conversation.activeMessageID == "a1")
        #expect(conversation.reader(for: "a1").state == .loaded)

        await conversation.toggle("a1")
        #expect(!conversation.isExpanded("a1"))

        await conversation.expandAll()
        #expect(conversation.isFullyExpanded)
        conversation.collapseAll()
        #expect(conversation.expandedIDs.isEmpty)
        #expect(conversation.activeMessageID == "a1")
    }

    @Test func aSingleMessageIsNoConversation() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let conversation = ConversationReaderModel(primary: reader(f))
        await conversation.open(emailId: "b1")
        #expect(conversation.messages.map(\.id) == ["b1"] && !conversation.isConversation)
        #expect(conversation.expandedIDs == ["b1"])
    }

    @Test func aMessageThatArrivesLaterShowsCollapsed() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        seedBodies(f, ids: ["a1", "s1", "a2", "a3"])
        let conversation = ConversationReaderModel(primary: reader(f))
        await conversation.open(emailId: "a3")

        try await f.store.upsertEmails([threaded("a4", at: 50, thread: "tA")])
        try await f.store.upsertThreads([ThreadSummary(id: "tA", emailIds: ["a1", "s1", "a2", "a3", "a4"], latestReceivedAt: baseDate)])
        #expect(try await eventually { conversation.messages.last?.id == "a4" })
        #expect(conversation.expandedIDs == ["a3"])
        conversation.close()
    }

    @Test func everyMessageIsRenderedBySanitizingItsOwnReader() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setDetail(detail(threaded("a2", at: 30, thread: "tA"), html: "<p>ok</p><script>alert(1)</script>"))
        f.backend.setDetail(detail(threaded("a3", at: 40, thread: "tA"), html: #"<p>new</p><iframe src="https://x.example"></iframe>"#))
        let conversation = ConversationReaderModel(primary: reader(f))
        await conversation.primary.open(emailId: "a2")
        await conversation.open(emailId: "a2")
        let first = try #require(conversation.reader(for: "a2").rendered?.html)
        let second = try #require(conversation.reader(for: "a3").rendered?.html)
        #expect(first.contains("ok") && !first.contains("<script"))
        #expect(second.contains("new") && !second.contains("<iframe"))
    }

    // MARK: Original source

    @Test func theOriginalSourceIsTheRawMessageAsText() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let raw = "From: bob@example.com\r\nSubject: Hi\r\nContent-Type: text/html\r\n\r\n<p onclick=\"x()\">Hello</p><script>alert(1)</script>\r\n"
        f.backend.setDownload(BlobRef(kind: .message, id: "b1"), data: Data(raw.utf8))
        let model = reader(f)
        let source = try await model.loadOriginalSource(emailId: "b1")
        #expect(f.backend.downloads == ["msg~b1"])
        #expect(source.text == raw && !source.isTruncated && source.totalBytes == raw.utf8.count)
        // Text only: nothing was rendered.
        #expect(model.rendered == nil && model.detail == nil)
    }

    @Test func aLongSourceIsCutAtALineEndWithANote() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let line = String(repeating: "x", count: 99) + "\n"
        let raw = String(repeating: line, count: (OriginalSource.maxBytes / 100) + 500)
        f.backend.setDownload(BlobRef(kind: .message, id: "b1"), data: Data(raw.utf8))
        let source = try await reader(f).loadOriginalSource(emailId: "b1")
        #expect(source.isTruncated)
        #expect(source.totalBytes == raw.utf8.count)
        #expect(source.text.utf8.count <= OriginalSource.maxBytes && source.text.hasSuffix("\n"))
        #expect(raw.hasPrefix(source.text))
    }

    @Test func invalidBytesDoNotFailTheView() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.backend.setDownload(BlobRef(kind: .message, id: "b1"), data: Data([0x53, 0xFF, 0x54]))
        let source = try await reader(f).loadOriginalSource(emailId: "b1")
        #expect(source.text == "S\u{FFFD}T")
    }

    @Test func theOpenMessageIsTheDefaultAndFailuresAreMapped() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let model = reader(f)
        await #expect(throws: LoadFailure.notFound) { try await model.loadOriginalSource() }

        f.backend.setDetail(detail(threaded("b1", at: 35, thread: "tB")))
        await model.open(emailId: "b1")
        f.backend.setDownloadError(JMAPError.http(.transport(.notConnectedToInternet)))
        await #expect(throws: LoadFailure.offline) { try await model.loadOriginalSource() }
    }

    @Test func savingWritesTheWholeSource() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let raw = Data(String(repeating: "line\n", count: 300_000).utf8)
        f.backend.setDownload(BlobRef(kind: .message, id: "b1"), data: raw)
        let file = FileManager.default.temporaryDirectory.appending(path: "original-\(UUID().uuidString).eml")
        defer { try? FileManager.default.removeItem(at: file) }
        try await reader(f).saveOriginalSource(emailId: "b1", to: file)
        #expect(try Data(contentsOf: file) == raw)
    }

    // MARK: Preloading

    @Test func prefetchFillsTheCacheOnceAndOnlyForKnownMessages() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setDetail(detail(threaded("b1", at: 35, thread: "tB"), text: "Next one"))
        let model = reader(f)

        await model.prefetchBody(emailId: "b1")
        #expect(f.backend.detailCalls == 1)
        #expect(try await f.store.body(emailId: "b1")?.text == "Next one")
        await model.prefetchBody(emailId: "b1")
        #expect(f.backend.detailCalls == 1)

        await model.prefetchBody(emailId: "unknown")
        #expect(f.backend.detailCalls == 1)
        // Opening the prefetched message needs no request.
        await model.open(emailId: "b1")
        #expect(model.state == .loaded && f.backend.detailCalls == 1)
    }

    @Test func prefetchFailuresAreSilent() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setDetailError(JMAPError.http(.transport(.notConnectedToInternet)))
        let model = reader(f)
        await model.prefetchBody(emailId: "b1")
        #expect(model.state == .idle)
        #expect(try await f.store.body(emailId: "b1") == nil)
    }
}
