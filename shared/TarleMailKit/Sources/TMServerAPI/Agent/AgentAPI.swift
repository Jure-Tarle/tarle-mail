import Foundation
import TMNetworking

/// B18 routes: the assistant. Scope `agent` (device keys from before B18 lack it and get ``APIError/forbidden(message:)``).
/// The assistant never sends: an assistant draft leaves the server only through ``confirmApproval(id:)``.
public struct AgentAPI: Sendable {
    let client: ServerAPIClient

    private static let base = ["api", "v1", "agent"]
    private static func mailbox(_ id: String) -> [URLQueryItem] { [URLQueryItem(name: "mailboxId", value: id)] }

    /// `{ enabled }`: the administrator can turn the assistant off for everyone.
    public func availability() async throws -> Bool {
        let answer: Availability = try await client.get(Self.base + ["availability"])
        return answer.enabled
    }

    /// Sends one chat turn and returns the stream of events. `conversationID` nil starts a new conversation; its id is
    /// the first event. `currentMessageID` is the mail the user has open. Never retried.
    public func chat(
        mailboxID: String, text: String, conversationID: String?, currentMessageID: String?, timeZone: String = TimeZone.current.identifier
    ) async throws -> AsyncThrowingStream<AgentEvent, any Error> {
        let body = ChatBody(mailboxId: mailboxID, conversationId: conversationID, text: text, timeZone: timeZone, currentMessageId: currentMessageID)
        let stream = try await client.lines(.post, Self.base + ["chat"], body: body)
        return AsyncThrowingStream { continuation in
            let reader = Task {
                do {
                    for try await line in stream.lines {
                        if let event = AgentEvent.decode(line: line) { continuation.yield(event) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
    }

    /// The newest 30 conversations in a mailbox.
    public func conversations(mailboxID: String) async throws -> [AgentConversation] {
        let answer: ConversationsEnvelope = try await client.get(Self.base + ["conversations"], query: Self.mailbox(mailboxID))
        return answer.conversations
    }

    public func history(conversationID: String, mailboxID: String) async throws -> [AgentHistoryMessage] {
        let answer: HistoryEnvelope = try await client.get(Self.base + ["conversations", conversationID], query: Self.mailbox(mailboxID))
        return answer.messages
    }

    public func deleteConversation(id: String) async throws {
        _ = try await client.perform(.delete, Self.base + ["conversations", id])
    }

    /// Runs an action the user approved in the chat (a `pending_approval` result). Already handled: `.conflict`.
    public func confirmAction(toolMessageID: String) async throws {
        _ = try await client.perform(.post, Self.base + ["actions", "confirm"], body: ConfirmActionBody(toolMessageId: toolMessageID))
    }

    /// Freezes the current revision of an assistant draft for review. A changed draft: `.conflict`.
    public func createApproval(draftID: String, revision: Int) async throws -> AgentApprovalCreated {
        try await client.send(.post, Self.base + ["approvals"], body: ApprovalBody(draftId: draftID, expectedRevision: revision))
    }

    public func approval(id: String) async throws -> AgentApproval {
        try await client.get(Self.base + ["approvals", id])
    }

    /// Sends (or schedules) the reviewed snapshot. Changed, expired or unknown: `.conflict`. Never retried.
    public func confirmApproval(id: String) async throws -> AgentSendResult {
        try client.decode(try await client.perform(.post, Self.base + ["approvals", id, "confirm"], idempotent: false))
    }

    /// Speech to text. `audio` is WAV, at most 8 MB; `language` is the interface language (`de`, `en`).
    public func transcribe(audio: Data, language: String) async throws -> String {
        let response = try await client.perform(
            .post, Self.base + ["transcribe"], query: [URLQueryItem(name: "language", value: language)], rawBody: audio,
            headers: ["Content-Type": "audio/wav"], idempotent: false)
        let answer: Transcript = try client.decode(response)
        return answer.text
    }

    /// The caller's last 30 automatic reply drafts in a mailbox.
    public func jobs(mailboxID: String) async throws -> [AgentJob] {
        let answer: JobsEnvelope = try await client.get(Self.base + ["jobs"], query: Self.mailbox(mailboxID))
        return answer.jobs
    }

    /// Queues a failed job again. Any other status: `.conflict`.
    public func retryJob(id: String) async throws {
        _ = try await client.perform(.post, Self.base + ["jobs", id, "retry"])
    }

    public func settings(mailboxID: String) async throws -> AgentSettingsResponse {
        try await client.get(Self.base + ["settings"], query: Self.mailbox(mailboxID))
    }

    /// Needs manage rights in the mailbox. Invalid rules or model: `.badRequest` with the server's reason.
    public func saveSettings(_ settings: AgentMailboxSettings) async throws {
        _ = try await client.perform(.put, Self.base + ["settings"], body: settings)
    }

    /// Rewrites a passage of a mail being written. `language` is required for ``AgentRewriteAction/translate``.
    public func rewrite(mailboxID: String, text: String, action: AgentRewriteAction, language: String? = nil) async throws -> String {
        let answer: Rewritten = try await client.send(
            .post, Self.base + ["rewrite"], body: RewriteBody(mailboxId: mailboxID, text: text, action: action, language: language))
        return answer.text
    }

    /// Writes a body from `instruction`, or revises `body` by it. `context` is the mail replied to or forwarded.
    public func compose(
        mailboxID: String, mode: AgentComposeMode, instruction: String, body: String, subject: String, context: String
    ) async throws -> AgentComposition {
        try await client.send(.post, Self.base + ["compose"], body: ComposeBody(
            mailboxId: mailboxID, mode: mode, instruction: instruction, body: body, subject: subject, context: context))
    }

    // MARK: Bodies and envelopes

    private struct Availability: Decodable { var enabled: Bool }
    private struct ChatBody: Encodable {
        var mailboxId: String
        var conversationId: String?
        var text: String
        var timeZone: String
        var currentMessageId: String?
    }
    private struct ConversationsEnvelope: Decodable { var conversations: [AgentConversation] }
    private struct HistoryEnvelope: Decodable { var messages: [AgentHistoryMessage] }
    private struct ConfirmActionBody: Encodable { var toolMessageId: String }
    private struct ApprovalBody: Encodable {
        var draftId: String
        var expectedRevision: Int
    }
    private struct Transcript: Decodable { var text: String }
    private struct JobsEnvelope: Decodable { var jobs: [AgentJob] }
    private struct RewriteBody: Encodable {
        var mailboxId: String
        var text: String
        var action: AgentRewriteAction
        var language: String?
    }
    private struct Rewritten: Decodable { var text: String }
    private struct ComposeBody: Encodable {
        var mailboxId: String
        var mode: AgentComposeMode
        var instruction: String
        var body: String
        var subject: String
        var context: String
    }
}
