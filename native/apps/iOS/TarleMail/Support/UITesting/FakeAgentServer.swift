#if DEBUG
import Foundation
import Synchronization
import TMNetworking

/// The assistant routes (`/api/v1/agent/*`, B18) for the UI tests, under `-uiAgent`: a chat that searches, drafts a
/// reply and asks to archive a mail, review and send of that draft, rewrite, dictation and the settings. Answers are
/// canned; nothing calls an AI provider.
final class FakeAgentServer: Sendable {
    private struct State {
        var sent = false
        var archived = false
        /// The saved settings as JSON (a dictionary of `Any` cannot cross the lock).
        var settings: Data?
        var log: [String] = []
    }

    private let state = Mutex(State())

    /// What the fake did, for tests.
    var log: [String] { state.withLock { $0.log } }

    func handle(_ request: HTTPRequest) -> HTTPResponse? {
        let path = request.url.path
        guard path.hasPrefix("/api/v1/agent/") else { return nil }
        let route = Array(path.split(separator: "/").dropFirst(3).map(String.init))
        let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        state.withLock { $0.log.append("\(request.method.rawValue) \(route.joined(separator: "/"))") }
        switch (request.method, route.first ?? "", route.count) {
        case (.get, "availability", 1):
            return Self.json(200, ["enabled": true])
        case (.post, "chat", 1) where body["mailboxId"] as? String == "all":
            return Self.ndjson([
                ["type": "conversation", "conversationId": "c-all"],
                ["type": "text", "text": "Across all mailboxes you received 12 mails in the last 7 days."],
                ["type": "done"],
            ])
        case (.post, "chat", 1):
            return chat(text: body["text"] as? String ?? "")
        case (.get, "conversations", 1):
            return Self.json(200, ["conversations": [Self.conversation]])
        case (.get, "conversations", 2):
            return Self.json(200, ["messages": [
                ["id": "h1", "conversationId": "c1", "role": "user", "content": "Summarize my unread mail", "toolName": NSNull(), "createdAt": Self.now],
                ["id": "h2", "conversationId": "c1", "role": "assistant", "content": "You have **two** unread mails.", "toolName": NSNull(), "createdAt": Self.now],
            ]])
        case (.delete, "conversations", 2):
            return Self.json(200, ["ok": true])
        case (.post, "actions", 2):
            state.withLock { $0.archived = true }
            return Self.json(200, ["action": "move_email", "status": "approved"])
        case (.post, "approvals", 1):
            return Self.json(200, ["approvalId": "a1", "status": "pending_approval", "expiresAt": Self.later, "reviewUrl": "/agent/review/a1"])
        case (.get, "approvals", 2):
            let sent = state.withLock { $0.sent }
            return Self.json(200, [
                "approvalId": "a1", "status": sent ? "sent" : "pending", "draftId": "agent-d1", "messageId": NSNull(),
                "expiresAt": Self.later, "stale": false, "unfamiliarRecipients": ["new.partner@example.org"],
                "snapshot": [
                    "from": "Ada Lovelace <ada@example.com>", "to": "Linus <linus@example.com>, new.partner@example.org", "cc": NSNull(),
                    "bcc": NSNull(), "subject": "Re: Kernel patch review", "text": "Hi Linus,\n\nthanks for the patch. I will review it by Friday.\n\nBest,\nAda",
                    "html": NSNull(), "mailboxId": FakeMailData.personal, "scheduledAt": NSNull(), "attachments": [Any](),
                ],
            ])
        case (.post, "approvals", 3):
            state.withLock { $0.sent = true }
            return Self.json(200, ["status": "sent", "messageId": "sent-1", "scheduled": false])
        case (.post, "transcribe", 1):
            return Self.json(200, ["text": "Fasse meine ungelesene Post zusammen"])
        case (.get, "jobs", 1):
            return Self.json(200, ["jobs": [
                ["id": "j1", "status": "failed", "reason": "The AI provider did not answer.", "draftId": NSNull(), "sourceMessageId": "e1", "createdAt": Self.now],
                ["id": "j2", "status": "completed", "reason": NSNull(), "draftId": "agent-d1", "sourceMessageId": "e2", "createdAt": Self.now],
            ]])
        case (.post, "jobs", 3):
            return Self.json(200, ["ok": true])
        case (.get, "settings", 1):
            return Self.json(200, [
                "settings": settings(), "models": ["claude-sonnet-5-5", "claude-haiku-5-5"], "canManage": true,
                "canConfigureProvider": false, "providerConfigured": true, "provider": ["kind": "anthropic", "model": "claude-sonnet-5-5"],
                "autoReplyEnabled": false, "reviewers": [["id": "u1", "name": "Ada Lovelace", "email": "ada@example.com"]],
            ])
        case (.put, "settings", 1):
            let saved = request.body
            state.withLock { $0.settings = saved }
            return Self.json(200, ["settings": body])
        case (.post, "compose", 1):
            let revising = body["mode"] as? String == "revise"
            let instruction = (body["instruction"] as? String ?? "").lowercased()
            let revised =
                if instruction.contains("short") || instruction.contains("kürz") { "Hi Grace, Friday works. See you then!" }
                else if instruction.contains("formal") || instruction.contains("förml") {
                    "Dear Ms Hopper,\n\nThank you for the invitation. Friday at noon suits me well. Could you let me know whether there is parking nearby?\n\nKind regards"
                } else if instruction.contains("polish") {
                    (body["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) + "\n\nBest regards"
                } else { "Hi Grace,\n\nFriday at noon works for me, and I will bring a bottle of wine. Is there parking nearby?\n\nSee you then" }
            return Self.json(200, [
                "subject": revising ? NSNull() as Any : "Lunch on Friday",
                "body": revising ? revised : "Hi Grace,\n\nFriday at noon works for me. Is there parking nearby?",
            ])
        case (.post, "rewrite", 1):
            let text = body["text"] as? String ?? ""
            let action = body["action"] as? String ?? ""
            let rewritten = action == "translate" ? "Hello, thanks for your message." : "Dear Grace,\n\nThank you for the plan. " + text.trimmingCharacters(in: .whitespacesAndNewlines)
            return Self.json(200, ["text": rewritten])
        default:
            return Self.json(404, ["error": "Not found"])
        }
    }

    private func settings() -> [String: Any] {
        let saved = state.withLock { $0.settings }
        if let saved, let object = try? JSONSerialization.jsonObject(with: saved) as? [String: Any] { return object }
        return [
            "mailboxId": FakeMailData.personal, "enabled": true, "modelId": NSNull(), "autoDraftEnabled": false,
            "reviewerUserId": NSNull(), "instructions": "", "autoDraftSkipSenders": "", "dailyLimit": 25,
        ]
    }

    private func chat(text: String) -> HTTPResponse {
        let archived = state.withLock { $0.archived }
        var lines: [[String: Any]] = [
            ["type": "conversation", "conversationId": "c1"],
            ["type": "tool", "id": "t1", "name": "search_emails", "state": "running"],
            ["type": "tool", "id": "t1", "name": "search_emails", "state": "complete", "recordId": "r1", "result": ["emails": [
                ["id": "e1", "from": "Grace Hopper <grace@example.com>", "subject": "Welcome to Tarle Mail", "snippet": "Hello"],
                ["id": "e2", "from": "Linus <linus@example.com>", "subject": "Kernel patch review", "snippet": "Please review"],
            ]]],
            ["type": "tool", "id": "t2", "name": "draft_reply", "state": "complete", "recordId": "r2",
             "result": ["draftId": "agent-d1", "revision": 1, "status": "draft_created", "composerUrl": "/drafts/agent-d1"]],
        ]
        if !archived {
            lines.append(["type": "tool", "id": "t3", "name": "move_email", "state": "complete", "recordId": "r3",
                          "result": ["status": "pending_approval", "action": "move_email", "emailId": "e1", "destination": "archive"]])
        }
        for chunk in ["I found two mails. ", "I saved a **reply draft** to Linus", " and can archive the welcome mail."] {
            lines.append(["type": "text", "text": chunk])
        }
        lines.append(["type": "done"])
        return Self.ndjson(lines)
    }

    private static func ndjson(_ lines: [[String: Any]]) -> HTTPResponse {
        let body = lines.compactMap { try? JSONSerialization.data(withJSONObject: $0) }.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
        let conversation = lines.first?["conversationId"] as? String ?? "c1"
        return HTTPResponse(status: 200, headers: ["Content-Type": "application/x-ndjson", "X-Conversation-Id": conversation], body: Data(body.utf8))
    }

    private static let now = "2026-12-01T09:00:00.000Z"
    private static var later: String { Date.now.addingTimeInterval(900).formatted(.iso8601) }
    private static var conversation: [String: Any] {
        [
            "id": "c1", "userId": "u1", "mailboxId": FakeMailData.personal, "title": "Unread mail", "createdAt": now, "updatedAt": now,
        ]
    }

    private static func json(_ status: Int, _ object: [String: Any]) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": "application/json"], body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }
}
#endif
