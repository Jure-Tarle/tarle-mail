import Foundation
import Testing
import TMNetworking
@testable import TMServerAPI

/// B18 (`/api/v1/agent/*`, docs/native-api-b18.md), the JSON routes. Chat and transcribe have their own tests.
let agentCases: [APICase] = [
    APICase(
        name: "agent availability", method: "GET", path: "/api/v1/agent/availability", response: #"{"enabled":true}"#,
        idempotent: true
    ) { client in
        let enabled = try await client.agent.availability()
        #expect(enabled)
    },
    APICase(
        name: "agent conversations", method: "GET", path: "/api/v1/agent/conversations", query: ["mailboxId": "mb1"],
        response: #"{"conversations":[{"id":"c1","userId":"u1","mailboxId":"mb1","title":"Lunch","createdAt":"2026-12-01T08:00:00.000Z","updatedAt":"2026-12-01T09:00:00.000Z"}]}"#,
        idempotent: true
    ) { client in
        let list = try await client.agent.conversations(mailboxID: "mb1")
        #expect(list.map(\.title) == ["Lunch"])
    },
    APICase(
        name: "agent history", method: "GET", path: "/api/v1/agent/conversations/c1", query: ["mailboxId": "mb1"],
        response: #"{"messages":[{"id":"r1","conversationId":"c1","role":"user","content":"Hi","toolName":null,"createdAt":"2026-12-01T08:00:00.000Z"},{"id":"r2","conversationId":"c1","role":"tool","content":"{\"status\":\"draft_created\",\"draftId\":\"d1\",\"revision\":1}","toolName":"draft_email","createdAt":"2026-12-01T08:00:01.000Z"}]}"#,
        idempotent: true
    ) { client in
        let rows = try await client.agent.history(conversationID: "c1", mailboxID: "mb1")
        #expect(rows.map(\.role) == [.user, .tool])
        #expect(AgentToolResult.parse(rows[1].content)?.draftID == "d1")
    },
    APICase(name: "agent delete conversation", method: "DELETE", path: "/api/v1/agent/conversations/c1", idempotent: true) { client in
        try await client.agent.deleteConversation(id: "c1")
    },
    APICase(
        name: "agent confirm action", method: "POST", path: "/api/v1/agent/actions/confirm", body: #"{"toolMessageId":"r9"}"#,
        response: #"{"action":"mark_email_read","status":"approved"}"#, idempotent: false
    ) { client in
        try await client.agent.confirmAction(toolMessageID: "r9")
    },
    APICase(
        name: "agent create approval", method: "POST", path: "/api/v1/agent/approvals", body: #"{"draftId":"d1","expectedRevision":2}"#,
        response: #"{"approvalId":"a1","status":"pending_approval","expiresAt":"2026-12-01T08:15:00.000Z","snapshot":{},"reviewUrl":"/agent/review/a1"}"#,
        idempotent: false
    ) { client in
        let created = try await client.agent.createApproval(draftID: "d1", revision: 2)
        #expect(created.approvalID == "a1")
    },
    APICase(
        name: "agent approval", method: "GET", path: "/api/v1/agent/approvals/a1",
        response: #"{"approvalId":"a1","status":"pending","draftId":"d1","messageId":null,"expiresAt":"2026-12-01T08:15:00.000Z","stale":false,"unfamiliarRecipients":["new@x.test"],"snapshot":{"from":"Ada <ada@one.test>","to":"new@x.test","cc":null,"bcc":null,"subject":"Hi","text":"Hello","html":"<p>Hello</p>","inReplyTo":null,"references":null,"threadId":null,"mailboxId":"mb1","scheduledAt":null,"attachments":[{"id":"f1","filename":"plan.pdf","size":2048,"digest":"abc"}]}}"#,
        idempotent: true
    ) { client in
        let approval = try await client.agent.approval(id: "a1")
        #expect(approval.unfamiliarRecipients == ["new@x.test"])
        #expect(approval.snapshot?.attachments.map(\.filename) == ["plan.pdf"])
        #expect(approval.stale == false)
    },
    APICase(
        name: "agent confirm approval", method: "POST", path: "/api/v1/agent/approvals/a1/confirm",
        response: #"{"status":"sent","messageId":"m9","scheduled":false}"#, idempotent: false
    ) { client in
        let result = try await client.agent.confirmApproval(id: "a1")
        #expect(result == AgentSendResult(status: "sent", messageID: "m9", scheduled: false))
    },
    APICase(
        name: "agent jobs", method: "GET", path: "/api/v1/agent/jobs", query: ["mailboxId": "mb1"],
        response: #"{"jobs":[{"id":"j1","status":"failed","reason":"Provider down","draftId":null,"sourceMessageId":"m1","createdAt":"2026-12-01T08:00:00.000Z"}]}"#,
        idempotent: true
    ) { client in
        let jobs = try await client.agent.jobs(mailboxID: "mb1")
        #expect(jobs.map(\.reason) == ["Provider down"])
    },
    APICase(name: "agent retry job", method: "POST", path: "/api/v1/agent/jobs/j1/retry", idempotent: false) { client in
        try await client.agent.retryJob(id: "j1")
    },
    APICase(
        name: "agent settings", method: "GET", path: "/api/v1/agent/settings", query: ["mailboxId": "mb1"],
        response: #"{"settings":{"mailboxId":"mb1","enabled":true,"modelId":"m","autoDraftEnabled":false,"reviewerUserId":"u1","instructions":"","autoDraftSkipSenders":"","dailyLimit":25},"models":["m"],"canManage":true,"canConfigureProvider":false,"providerConfigured":true,"provider":{"kind":"anthropic","model":"m"},"autoReplyEnabled":false,"reviewers":[{"id":"u1","name":"Ada","email":"ada@one.test"}]}"#,
        idempotent: true
    ) { client in
        let answer = try await client.agent.settings(mailboxID: "mb1")
        #expect(answer.settings.dailyLimit == 25)
        #expect(answer.canManage)
    },
    APICase(
        name: "agent save settings", method: "PUT", path: "/api/v1/agent/settings",
        body: #"{"mailboxId":"mb1","enabled":true,"modelId":"m","autoDraftEnabled":true,"reviewerUserId":"u1","instructions":"Short.","autoDraftSkipSenders":"@news.test","dailyLimit":10}"#,
        idempotent: true
    ) { client in
        try await client.agent.saveSettings(AgentMailboxSettings(
            mailboxID: "mb1", modelID: "m", autoDraftEnabled: true, reviewerUserID: "u1", instructions: "Short.",
            autoDraftSkipSenders: "@news.test", dailyLimit: 10))
    },
    APICase(
        name: "agent rewrite", method: "POST", path: "/api/v1/agent/rewrite",
        body: #"{"mailboxId":"mb1","text":"hallo","action":"translate","language":"English"}"#, response: #"{"text":"Hello"}"#,
        idempotent: false
    ) { client in
        let text = try await client.agent.rewrite(mailboxID: "mb1", text: "hallo", action: .translate, language: "English")
        #expect(text == "Hello")
    },
    APICase(
        name: "agent compose", method: "POST", path: "/api/v1/agent/compose",
        body: #"{"mailboxId":"mb1","mode":"write","instruction":"Sag zu","body":"","subject":"","context":"Lunch?"}"#,
        response: #"{"subject":"Re: Lunch","body":"Gerne!"}"#,
        idempotent: false
    ) { client in
        let answer = try await client.agent.compose(
            mailboxID: "mb1", mode: .write, instruction: "Sag zu", body: "", subject: "", context: "Lunch?")
        #expect(answer == AgentComposition(subject: "Re: Lunch", body: "Gerne!"))
    },
]

@Suite struct AgentStreamTests {
    private static let stream = """
        {"type":"conversation","conversationId":"c1"}
        {"type":"tool","id":"t1","name":"draft_email","state":"running"}
        {"type":"tool","id":"t1","name":"draft_email","state":"complete","recordId":"r1","result":{"draftId":"d1","revision":1,"status":"draft_created","composerUrl":"/drafts/d1"}}

        {"type":"future-event","x":1}
        not json
        {"type":"text","text":"Saved "}
        {"type":"text","text":"a draft."}
        {"type":"done"}
        """

    /// The real `URLSession` transport reads the body line by line; unknown and malformed lines are skipped.
    @Test func chatStreamsEventsOverURLSession() async throws {
        let stub = Stub.make(headers: ["Content-Type": "application/x-ndjson", "X-Conversation-Id": "c1"], body: Self.stream)
        var events: [AgentEvent] = []
        for try await event in try await stub.client.agent.chat(mailboxID: "mb1", text: "Reply", conversationID: nil, currentMessageID: "m1", timeZone: "Europe/Berlin") {
            events.append(event)
        }
        #expect(events.count == 6)
        #expect(events.first == .conversation(id: "c1"))
        guard case .tool(let tool) = events[2] else {
            Issue.record("expected the finished tool")
            return
        }
        #expect(tool.state == .complete)
        #expect(tool.recordID == "r1")
        #expect(tool.result?.draftID == "d1")
        #expect(events.last == .done)

        let request = try #require(stub.requests.first)
        #expect(request.path == "/api/v1/agent/chat")
        #expect(request.headers["Accept"] == "application/x-ndjson")
        #expect(request.headers["Authorization"] == "Bearer \(Stub.key)")
        let body = try #require(request.jsonBody)
        #expect(body == ["mailboxId": "mb1", "text": "Reply", "timeZone": "Europe/Berlin", "currentMessageId": "m1"] as NSDictionary)
    }

    @Test func chatWithoutTheScopeIsForbidden() async throws {
        let stub = Stub.make(status: 403, body: #"{"error":"Forbidden"}"#)
        await #expect(throws: APIError.forbidden(message: "Forbidden")) {
            _ = try await stub.client.agent.chat(mailboxID: "mb1", text: "Hi", conversationID: nil, currentMessageID: nil)
        }
    }

    /// A transport without streaming (the in-memory fakes) hands back the whole body, split the same way.
    @Test func chatFallsBackToAWholeBody() async throws {
        let http = RecordingHTTP(body: Self.stream)
        let client = ServerAPIClient(baseURL: URL(string: "https://mail.example.com")!, credential: Credential(bearerKey: Stub.key), http: http)
        var count = 0
        for try await _ in try await client.agent.chat(mailboxID: "mb1", text: "Hi", conversationID: "c1", currentMessageID: nil) { count += 1 }
        #expect(count == 6)
        #expect(http.requests.withLock { $0.first?.idempotent } == false)
    }

    @Test func toolResultsDecodeLeniently() {
        #expect(AgentEvent.decode(line: #"{"type":"tool","id":"t","name":"x","state":"failed","result":"Mailbox not found"}"#)
            == .tool(AgentToolEvent(id: "t", name: "x", state: .failed, result: AgentToolResult(message: "Mailbox not found"))))
        let pending = AgentToolResult.parse(#"{"draftId":"d1","revision":2,"status":"pending_approval","reviewUrl":"/agent/review/apr%201"}"#)
        #expect(pending?.isPendingApproval == true)
        #expect(pending?.approvalID == "apr 1")
        #expect(AgentToolResult.parse(#"[{"id":"m1"}]"#)?.status == nil)
        #expect(AgentEvent.decode(line: #"{"type":"tool","id":"t","name":"x","state":"exploded"}"#) == nil)
    }

    @Test func transcribeSendsWAVAndReturnsText() async throws {
        let stub = Stub.make(body: #"{"text":"Hallo Welt"}"#)
        let audio = Data([0x52, 0x49, 0x46, 0x46])
        #expect(try await stub.client.agent.transcribe(audio: audio, language: "de") == "Hallo Welt")
        let request = try #require(stub.requests.first)
        #expect(request.path == "/api/v1/agent/transcribe")
        #expect(request.query == ["language": "de"])
        #expect(request.headers["Content-Type"] == "audio/wav")
        #expect(request.body == audio)
    }
}
