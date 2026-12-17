import Foundation
import Synchronization
import Testing
import TMNetworking
@testable import TMServerAPI
@testable import TMFeatures

private func agentAPI(_ http: FakeHTTP) -> AgentAPI {
    ServerAPIClient(baseURL: URL(string: "https://mail.example.test")!, credential: Credential(bearerKey: "ep_test_key"), http: http).agent
}

private let chatStream = """
    {"type":"conversation","conversationId":"c1"}
    {"type":"text","text":"Let me look. "}
    {"type":"reclassify","text":"Let me look. "}
    {"type":"tool","id":"t1","name":"move_email","state":"running"}
    {"type":"tool","id":"t1","name":"move_email","state":"complete","recordId":"r1","result":{"status":"pending_approval","action":"move_email","emailId":"m1","destination":"archive"}}
    {"type":"tool","id":"t2","name":"draft_email","state":"complete","recordId":"r2","result":{"status":"draft_created","draftId":"d1","revision":3}}
    {"type":"text","text":"Saved "}
    {"type":"text","text":"a draft."}
    {"type":"done"}
    """

@MainActor
struct AgentChatModelTests {
    @Test func aTurnStreamsTextAndToolCards() async throws {
        let http = FakeHTTP()
        http.json("POST", "/api/v1/agent/chat", chatStream)
        let model = AgentChatModel(api: agentAPI(http), mailboxID: "mb1", currentMessageID: "m1")

        model.send("  Archive this and reply  ")
        try await waitUntil { !model.isResponding }

        #expect(model.conversationID == "c1")
        #expect(model.items.count == 4)
        #expect(model.items[0].kind == .user("Archive this and reply"))
        // The text before the tool call was thinking, so it was taken back.
        guard case .tool(let move) = model.items[1].kind, case .tool(let draft) = model.items[2].kind else {
            Issue.record("expected two tool cards")
            return
        }
        #expect(move.confirmation == .waiting)
        #expect(draft.confirmation == .none)
        #expect(draft.draft?.id == "d1")
        #expect(draft.draft?.revision == 3)
        #expect(model.items[3].kind == .assistant("Saved a draft."))
        let body = try jsonBody(http.requests("POST", "/api/v1/agent/chat").first)
        #expect(body["currentMessageId"] as? String == "m1")
        #expect(body["conversationId"] == nil)
    }

    @Test func aSecondTurnContinuesTheConversation() async throws {
        let http = FakeHTTP()
        http.json("POST", "/api/v1/agent/chat", chatStream)
        let model = AgentChatModel(api: agentAPI(http), mailboxID: "mb1")
        model.send("One")
        model.send("Two")
        #expect(model.queued == ["Two"])
        try await waitUntil { !model.isResponding && model.queued.isEmpty && http.requests("POST", "/api/v1/agent/chat").count == 2 }
        try await waitUntil { !model.isResponding }
        let second = try jsonBody(http.requests("POST", "/api/v1/agent/chat").last)
        #expect(second["conversationId"] as? String == "c1")
        #expect(second["text"] as? String == "Two")
    }

    @Test func confirmingRunsTheActionOnce() async throws {
        let http = FakeHTTP()
        http.json("POST", "/api/v1/agent/chat", chatStream)
        http.json("POST", "/api/v1/agent/actions/confirm", #"{"status":"approved"}"#)
        let model = AgentChatModel(api: agentAPI(http), mailboxID: "mb1")
        model.send("Archive")
        try await waitUntil { !model.isResponding }

        let cardID = model.items[1].id
        await model.confirm(cardID)
        await model.confirm(cardID)

        guard case .tool(let card) = model.items[1].kind else { return }
        #expect(card.confirmation == .confirmed)
        let requests = http.requests("POST", "/api/v1/agent/actions/confirm")
        #expect(requests.count == 1)
        #expect(try jsonBody(requests.first)["toolMessageId"] as? String == "r1")
    }

    @Test func aKeyWithoutTheScopeAsksToSignInAgain() async throws {
        let http = FakeHTTP()
        http.fail("GET", "/api/v1/agent/availability", .forbidden(body: Data(#"{"error":"Forbidden"}"#.utf8)))
        http.fail("POST", "/api/v1/agent/chat", .forbidden(body: Data(#"{"error":"Forbidden"}"#.utf8)))
        let model = AgentChatModel(api: agentAPI(http), mailboxID: "mb1")
        await model.checkAvailability()
        #expect(model.availability == .needsSignIn)

        model.send("Hi")
        try await waitUntil { !model.isResponding }
        #expect(model.items.last?.kind == .error(String(localized: "Sign in again to use the assistant.")))
    }

    @Test func anOpenedConversationShowsItsHistory() async throws {
        let http = FakeHTTP()
        http.json(
            "GET", "/api/v1/agent/conversations/c1",
            #"{"messages":[{"id":"r1","conversationId":"c1","role":"user","content":"Hi","toolName":null,"createdAt":"2026-12-01T08:00:00.000Z"},{"id":"r2","conversationId":"c1","role":"tool","content":"thinking","toolName":"__reasoning__","createdAt":"2026-12-01T08:00:01.000Z"},{"id":"r3","conversationId":"c1","role":"tool","content":"{\"status\":\"pending_approval\",\"emailId\":\"m1\"}","toolName":"mark_email_read","createdAt":"2026-12-01T08:00:02.000Z"},{"id":"r4","conversationId":"c1","role":"assistant","content":"Done.","toolName":null,"createdAt":"2026-12-01T08:00:03.000Z"}]}"#
        )
        let model = AgentChatModel(api: agentAPI(http), mailboxID: "mb1")
        await model.open(AgentConversation(id: "c1", title: "Hi", createdAt: .now, updatedAt: .now))

        #expect(model.conversationID == "c1")
        #expect(model.items.map(\.id) == ["r1", "r3", "r4"])
        guard case .tool(let card) = model.items[1].kind else { return }
        #expect(card.confirmation == .waiting)
        #expect(card.recordID == "r3")
    }

    @Test func linksOpenTheAppsOwnScreens() {
        #expect(AgentLink(path: "/inbox/m1") == .message(id: "m1"))
        #expect(AgentLink(path: "/drafts/d%201") == .draft(id: "d 1"))
        #expect(AgentLink(path: "/agent/review/a1?from=chat") == .review(approvalID: "a1"))
        #expect(AgentLink(path: "/calendar/confirm/x") == .web(path: "/calendar/confirm/x"))
        let server = URL(string: "https://mail.example.test")!
        #expect(AgentLink(path: "/calendar/confirm/x?t=1").webURL(server: server)?.absoluteString == "https://mail.example.test/calendar/confirm/x?t=1")
        // Only paths on the user's own server open.
        #expect(AgentLink(path: "//evil.test/x").webURL(server: server) == nil)
        #expect(AgentLink(path: "https://evil.test/x").webURL(server: server) == nil)
        #expect(AgentLink(path: "/inbox/m1").webURL(server: server) == nil)
    }

    /// A link the model wrote into its answer (a mail it read can steer it) opens only on the user's own server.
    @Test func linksInAnswersOpenOnlyOnTheOwnServer() {
        let server = URL(string: "https://mail.example.test")!
        func link(_ string: String) -> AgentLink? { AgentLink(answerURL: URL(string: string)!, server: server) }
        #expect(link("/inbox/m1") == .message(id: "m1"))
        #expect(link("https://mail.example.test/drafts/d1") == .draft(id: "d1"))
        #expect(link("https://MAIL.example.test/calendar/confirm/x?t=1") == .web(path: "/calendar/confirm/x?t=1"))
        #expect(link("https://evil.test/login") == nil)
        #expect(link("http://mail.example.test/inbox/m1") == nil)
        #expect(link("https://mail.example.test.evil.test/inbox/m1") == nil)
        #expect(link("https://mail.example.test:8443/inbox/m1") == nil)
        #expect(link("javascript:alert(1)") == nil)
        #expect(link("mailto:ada@example.com") == nil)
        #expect(link("//evil.test/x") == nil)
        #expect(link("inbox/m1") == nil)
    }
}

@MainActor
struct AgentReviewModelTests {
    private let approval = #"{"approvalId":"a1","status":"pending","draftId":"d1","messageId":null,"expiresAt":"2026-12-01T08:15:00.000Z","stale":false,"unfamiliarRecipients":["new@x.test"],"snapshot":{"from":"Ada <ada@one.test>","to":"new@x.test","cc":null,"bcc":null,"subject":"Hi","text":"Hello","html":null,"mailboxId":"mb1","scheduledAt":null,"attachments":[]}}"#

    @Test func reviewsTheDraftRevisionAndSendsIt() async throws {
        let http = FakeHTTP()
        http.json("POST", "/api/v1/agent/approvals", #"{"approvalId":"a1","status":"pending_approval","expiresAt":"2026-12-01T08:15:00.000Z"}"#)
        http.json("GET", "/api/v1/agent/approvals/a1", approval)
        http.json("POST", "/api/v1/agent/approvals/a1/confirm", #"{"status":"sent","messageId":"m9","scheduled":false}"#)
        let model = AgentReviewModel(api: agentAPI(http), draftID: "d1", revision: 3)

        await model.load()
        guard case .ready(let loaded) = model.state else {
            Issue.record("expected the snapshot, got \(model.state)")
            return
        }
        #expect(loaded.unfamiliarRecipients == ["new@x.test"])
        #expect(try jsonBody(http.requests("POST", "/api/v1/agent/approvals").first)["expectedRevision"] as? Int == 3)

        await model.send()
        #expect(model.state == .sent(scheduled: false))
    }

    @Test func aChangedDraftMustBeReviewedAgain() async throws {
        let http = FakeHTTP()
        http.json("GET", "/api/v1/agent/approvals/a1", approval)
        http.fail("POST", "/api/v1/agent/approvals/a1/confirm", .client(status: 409, body: Data(#"{"error":"Draft changed"}"#.utf8)))
        let model = AgentReviewModel(api: agentAPI(http), approvalID: "a1")
        await model.load()
        await model.send()
        #expect(model.state == .outdated)
        #expect(model.reviewedDraftID == nil)
    }

    @Test func aStaleApprovalIsOutdatedAtOnce() async throws {
        let http = FakeHTTP()
        http.json("GET", "/api/v1/agent/approvals/a1", approval.replacingOccurrences(of: #""stale":false"#, with: #""stale":true"#))
        let model = AgentReviewModel(api: agentAPI(http), approvalID: "a1")
        await model.load()
        #expect(model.state == .outdated)
        #expect(http.requests("POST", "/api/v1/agent/approvals/a1/confirm").isEmpty)
    }

    @Test func aFailedSendKeepsTheReviewOpen() async throws {
        let http = FakeHTTP()
        http.json("GET", "/api/v1/agent/approvals/a1", approval)
        http.fail("POST", "/api/v1/agent/approvals/a1/confirm", .transport(.notConnectedToInternet))
        let model = AgentReviewModel(api: agentAPI(http), approvalID: "a1")
        await model.load()
        await model.send()
        guard case .ready = model.state else {
            Issue.record("expected the review to stay open")
            return
        }
        #expect(model.sendFailure == String(localized: "The assistant needs an internet connection."))
    }
}

@MainActor
struct RewriteModelTests {
    @Test func aSuggestionReplacesOnlyWhenAccepted() async throws {
        let http = FakeHTTP()
        http.json("POST", "/api/v1/agent/rewrite", #"{"text":"Hello Bob,"}"#)
        let model = RewriteModel(api: agentAPI(http), mailboxID: "mb1")
        await model.rewrite("hallo bob", action: .translate, language: "English")
        #expect(model.state == .suggestion(original: "hallo bob", rewritten: "Hello Bob,", action: .translate))
        let body = try jsonBody(http.requests("POST", "/api/v1/agent/rewrite").first)
        #expect(body["language"] as? String == "English")
        #expect(model.accept() == "Hello Bob,")
        #expect(model.state == .idle)
        #expect(model.accept() == nil)
    }

    @Test func emptyOrTooLongTextIsNotSent() async {
        let http = FakeHTTP()
        let model = RewriteModel(api: agentAPI(http), mailboxID: "mb1")
        await model.rewrite("   ", action: .improve)
        await model.rewrite(String(repeating: "a", count: RewriteModel.maxLength + 1), action: .improve)
        #expect(http.requests("POST", "/api/v1/agent/rewrite").isEmpty)
        #expect(model.state == .idle)
    }

    @Test func aProviderErrorIsShown() async {
        let http = FakeHTTP()
        http.fail("POST", "/api/v1/agent/rewrite", .server(status: 502, body: Data(#"{"error":"The AI provider failed"}"#.utf8)))
        let model = RewriteModel(api: agentAPI(http), mailboxID: "mb1")
        await model.rewrite("text", action: .shorten)
        guard case .failed = model.state else {
            Issue.record("expected a failure, got \(model.state)")
            return
        }
    }
}

@MainActor
struct ComposeWriteModelTests {
    @Test func anEmptyDraftIsWrittenAndATextIsRevised() async throws {
        let http = FakeHTTP()
        http.json("POST", "/api/v1/agent/compose", #"{"subject":"Lunch","body":"Gerne am Freitag."}"#)
        let model = ComposeWriteModel(api: agentAPI(http), mailboxID: "mb1")
        await model.write("  Sag Anna zu  ", draft: "  ", subject: "", context: "Freitag?")
        #expect(model.state == .result(AgentComposition(subject: "Lunch", body: "Gerne am Freitag."), mode: .write))
        var body = try jsonBody(http.requests("POST", "/api/v1/agent/compose").first)
        #expect(body["mode"] as? String == "write")
        #expect(body["instruction"] as? String == "Sag Anna zu")
        #expect(body["context"] as? String == "Freitag?")

        await model.write("kürzer", draft: "Hallo Anna, sehr gerne komme ich am Freitag.", subject: "Lunch", context: "")
        body = try jsonBody(http.requests("POST", "/api/v1/agent/compose").last)
        #expect(body["mode"] as? String == "revise")
        #expect(model.accept()?.body == "Gerne am Freitag.")
        #expect(model.state == .idle)
    }

    @Test func refiningRevisesTheShownVersionAndKeepsTheEarlierOnes() async throws {
        let http = FakeHTTP()
        http.json("POST", "/api/v1/agent/compose", #"{"subject":"Lunch","body":"Gerne am Freitag."}"#)
        let model = ComposeWriteModel(api: agentAPI(http), mailboxID: "mb1")
        await model.write("Sag Anna zu", draft: "", subject: "", context: "Freitag?")
        // The user edits the suggestion before refining it: the edit is what gets refined.
        model.edit("Gerne am Freitag, ich bringe Wein mit.")
        await model.refine("kürzer", subject: "", context: "Freitag?")
        let body = try jsonBody(http.requests("POST", "/api/v1/agent/compose").last)
        #expect(body["mode"] as? String == "revise")
        #expect(body["body"] as? String == "Gerne am Freitag, ich bringe Wein mit.")
        #expect(model.versions.map(\.body) == ["Gerne am Freitag, ich bringe Wein mit.", "Gerne am Freitag."])
        #expect(model.index == 1)

        model.show(0)
        #expect(model.current?.body == "Gerne am Freitag, ich bringe Wein mit.")
        model.show(5)
        #expect(model.index == 0)
        // Insert takes the version on screen, with the subject of the first one.
        #expect(model.accept() == AgentComposition(subject: "Lunch", body: "Gerne am Freitag, ich bringe Wein mit."))
        #expect(model.versions.isEmpty && model.state == .idle)
    }

    @Test func anEmptyInstructionIsNotSent() async {
        let http = FakeHTTP()
        let model = ComposeWriteModel(api: agentAPI(http), mailboxID: "mb1")
        await model.write("   ", draft: "", subject: "", context: "")
        #expect(http.requests("POST", "/api/v1/agent/compose").isEmpty)
        #expect(model.state == .idle)
    }

    @Test func aProviderErrorIsShown() async {
        let http = FakeHTTP()
        http.fail("POST", "/api/v1/agent/compose", .server(status: 502, body: Data(#"{"error":"The AI provider failed"}"#.utf8)))
        let model = ComposeWriteModel(api: agentAPI(http), mailboxID: "mb1")
        await model.write("Schreib was", draft: "", subject: "", context: "")
        guard case .failed = model.state else {
            Issue.record("expected a failure, got \(model.state)")
            return
        }
    }
}

@MainActor
struct AgentSettingsModelTests {
    private let settings = #"{"settings":{"mailboxId":"mb1","enabled":true,"modelId":"m","autoDraftEnabled":false,"reviewerUserId":"u1","instructions":"","autoDraftSkipSenders":"","dailyLimit":25},"models":["m"],"canManage":true,"providerConfigured":true,"provider":null,"autoReplyEnabled":false,"reviewers":[]}"#

    @Test func savesAndRetries() async throws {
        let http = FakeHTTP()
        http.json("GET", "/api/v1/agent/settings", settings)
        http.json("PUT", "/api/v1/agent/settings", #"{"settings":{}}"#)
        http.json("GET", "/api/v1/agent/jobs", #"{"jobs":[{"id":"j1","status":"failed","reason":"x","draftId":null,"sourceMessageId":"m1","createdAt":"2026-12-01T08:00:00.000Z"}]}"#)
        http.json("POST", "/api/v1/agent/jobs/j1/retry", #"{"ok":true}"#)
        let model = AgentSettingsModel(api: agentAPI(http), mailboxID: "mb1")
        await model.loadable.load()
        await model.jobs.load()

        var changed = try #require(model.loadable.value?.settings)
        changed.autoDraftEnabled = true
        #expect(await model.save(changed))
        #expect(model.loadable.value?.settings.autoDraftEnabled == true)
        #expect(try jsonBody(http.requests("PUT", "/api/v1/agent/settings").first)["autoDraftEnabled"] as? Bool == true)

        #expect(await model.retry(try #require(model.jobs.value?.first)))
        #expect(http.requests("GET", "/api/v1/agent/jobs").count == 2)
        #expect(http.requests("GET", "/api/v1/agent/jobs").last?.url.query?.contains("mailboxId=mb1") == true)
    }

    @Test func withoutManageRightsNothingIsSaved() async throws {
        let http = FakeHTTP()
        http.json("GET", "/api/v1/agent/settings", settings.replacingOccurrences(of: #""canManage":true"#, with: #""canManage":false"#))
        let model = AgentSettingsModel(api: agentAPI(http), mailboxID: "mb1")
        await model.loadable.load()
        #expect(await model.save(try #require(model.loadable.value?.settings)) == false)
        #expect(http.requests("PUT", "/api/v1/agent/settings").isEmpty)
    }
}

@MainActor
struct DictationTests {
    @Test func wavHeaderAndSamples() {
        let data = WAVEncoder.encode(samples: [0, 1, -1, 2])
        #expect(data.count == 44 + 8)
        #expect(String(decoding: data.prefix(4), as: UTF8.self) == "RIFF")
        #expect(String(decoding: data[8..<12], as: UTF8.self) == "WAVE")
        let rate = data[24..<28].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        #expect(UInt32(littleEndian: rate) == 16_000)
        let samples = data[44...].withUnsafeBytes { raw in (0..<4).map { Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) } }
        #expect(samples == [0, Int16.max, -Int16.max, Int16.max])
    }

    @Test func transcribesWhatWasSaidAndIgnoresASlip() async {
        let uploads = UploadCounter()
        let model = DictationModel { data in
            uploads.increment()
            #expect(data.count == 44 + 16_000 * 2)
            return " Hallo Welt "
        }
        var text: String?
        await model.finishForTesting(samples: [Float](repeating: 0.1, count: 16_000)) { text = $0 }
        #expect(text == "Hallo Welt")
        #expect(model.state == .idle)

        await model.finishForTesting(samples: [Float](repeating: 0.1, count: 100)) { _ in Issue.record("no text expected") }
        #expect(uploads.value == 1)
    }
}

private final class UploadCounter: Sendable {
    private let count = Mutex(0)
    func increment() { count.withLock { $0 += 1 } }
    var value: Int { count.withLock { $0 } }
}

/// Polls the main actor until `condition` holds (streams finish on their own task).
@MainActor
func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { throw CancellationError() }
        try await Task.sleep(for: .milliseconds(5))
    }
}

struct RewriteScopeTests {
    @Test func theQuotedOriginalIsNotRewritten() {
        let quote = "\n\nOn Monday, Ada wrote:\n> Hi"
        #expect(RewriteModel.ownLength(of: "Thanks!" + quote, openedWith: quote) == 7)
        #expect(RewriteModel.ownLength(of: "Thanks!", openedWith: "") == 7)
        // The user changed the quote: all of it is theirs.
        #expect(RewriteModel.ownLength(of: "Thanks! > changed", openedWith: quote) == 17)
        #expect(RewriteModel.ownLength(of: quote, openedWith: quote) == 0)
    }
}
