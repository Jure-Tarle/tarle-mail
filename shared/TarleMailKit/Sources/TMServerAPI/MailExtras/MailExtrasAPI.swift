import Foundation

/// B3 routes: snooze, scheduled send, counts, follow-ups, templates, notes, unsubscribe, sender details,
/// open tracking and save-to-Drive. Scope `mail:extras` (`POST /api/v1/send` also needs it; save-to-Drive adds `drive`).
public struct MailExtrasAPI: Sendable {
    let client: ServerAPIClient

    private static let v1 = ["api", "v1"]
    private static func message(_ id: String, _ rest: String...) -> [String] { v1 + ["messages", id] + rest }

    // MARK: Snooze

    /// Hides an inbox message until `date`. Setting the same time again is harmless, so a retry is allowed.
    public func snooze(messageID: String, until date: Date) async throws {
        _ = try await client.perform(
            .post, Self.message(messageID, "snooze"), body: SnoozeBody(snoozedUntil: date), idempotent: true)
    }

    public func clearSnooze(messageID: String) async throws {
        _ = try await client.perform(.delete, Self.message(messageID, "snooze"))
    }

    // MARK: Lists and counts

    /// `GET /api/v1/messages?view=snoozed|scheduled`.
    public func list(view: MessageListView, query: MessageListQuery = MessageListQuery()) async throws -> MessageListPage {
        try await client.get(Self.v1 + ["messages"], query: [URLQueryItem(name: "view", value: view.rawValue)] + query.queryItems)
    }

    /// `GET /api/v1/scheduled`: the queued sends, each with `scheduledAt`.
    public func scheduled(query: MessageListQuery = MessageListQuery()) async throws -> MessageListPage {
        try await client.get(Self.v1 + ["scheduled"], query: query.queryItems)
    }

    /// `GET /api/v1/messages/counts`, for one mailbox or all that the key reaches.
    public func counts(mailboxID: String? = nil) async throws -> MessageCounts {
        let envelope: CountsEnvelope = try await client.get(
            Self.v1 + ["messages", "counts"], query: mailboxID.map { [URLQueryItem(name: "mailboxId", value: $0)] } ?? [])
        return envelope.counts
    }

    // MARK: Scheduled send

    /// `POST /api/v1/send` with `scheduledAt`. Not retried: a repeat would queue the message twice.
    public func schedule(_ send: ScheduledSend) async throws -> ScheduledSendResult {
        try await client.send(.post, Self.v1 + ["send"], body: send)
    }

    /// Moves a queued send to a new time and returns the time the server stored.
    public func reschedule(messageID: String, to date: Date) async throws -> Date? {
        let result: RescheduleResult = try await client.send(
            .post, Self.message(messageID, "reschedule"), body: RescheduleBody(scheduledAt: date), idempotent: true)
        return result.scheduledAt
    }

    /// Cancels the send and returns the message to Drafts.
    public func cancelSchedule(messageID: String) async throws {
        _ = try await client.perform(.post, Self.message(messageID, "cancel-schedule"))
    }

    /// Sends a queued message at once.
    public func sendNow(messageID: String) async throws {
        _ = try await client.perform(.post, Self.message(messageID, "send-now"))
    }

    // MARK: Follow-ups

    /// Reminders that came due without a reply, newest first (at most 50).
    public func followUps(mailboxID: String? = nil) async throws -> [DueFollowUp] {
        let envelope: FollowUpsEnvelope = try await client.get(
            Self.v1 + ["follow-ups"], query: mailboxID.map { [URLQueryItem(name: "mailboxId", value: $0)] } ?? [])
        return envelope.followUps
    }

    /// `POST /api/v1/follow-ups`: arms a reminder `days` after now on a sent message.
    public func armFollowUp(messageID: String, days: Int) async throws -> FollowUp {
        let envelope: FollowUpEnvelope = try await client.send(
            .post, Self.v1 + ["follow-ups"], body: ArmFollowUpBody(messageId: messageID, days: days))
        return envelope.followUp
    }

    /// `POST /api/v1/messages/{id}/follow-up`: arms or re-arms the reminder.
    public func setFollowUp(messageID: String, days: Int) async throws -> FollowUp {
        let envelope: FollowUpEnvelope = try await client.send(
            .post, Self.message(messageID, "follow-up"), body: DaysBody(days: days))
        return envelope.followUp
    }

    public func dismissFollowUp(id: String) async throws {
        _ = try await client.perform(
            .patch, Self.v1 + ["follow-ups", id], body: FollowUpAction(action: "dismiss", days: nil), idempotent: true)
    }

    public func snoozeFollowUp(id: String, days: Int) async throws {
        _ = try await client.perform(
            .patch, Self.v1 + ["follow-ups", id], body: FollowUpAction(action: "snooze", days: days), idempotent: true)
    }

    /// Dismisses the reminder, like ``dismissFollowUp(id:)``.
    public func deleteFollowUp(id: String) async throws {
        _ = try await client.perform(.delete, Self.v1 + ["follow-ups", id])
    }

    // MARK: Templates

    public func templates() async throws -> [MessageTemplate] {
        let envelope: TemplatesEnvelope = try await client.get(Self.v1 + ["templates"])
        return envelope.templates
    }

    public func createTemplate(_ template: NewTemplate) async throws -> MessageTemplate {
        let envelope: TemplateEnvelope = try await client.send(.post, Self.v1 + ["templates"], body: template)
        return envelope.template
    }

    public func updateTemplate(id: String, _ update: TemplateUpdate) async throws -> MessageTemplate {
        let envelope: TemplateEnvelope = try await client.send(
            .patch, Self.v1 + ["templates", id], body: update, idempotent: true)
        return envelope.template
    }

    public func deleteTemplate(id: String) async throws {
        _ = try await client.perform(.delete, Self.v1 + ["templates", id])
    }

    // MARK: Notes

    /// Notes of the message's conversation, oldest first.
    public func notes(messageID: String) async throws -> [ConversationNote] {
        let envelope: NotesEnvelope = try await client.get(Self.message(messageID, "notes"))
        return envelope.notes
    }

    /// `attachToMessage` ties the note to this email instead of the whole conversation. `html` is 1 to 40000 characters.
    public func addNote(messageID: String, html: String, attachToMessage: Bool = false) async throws -> ConversationNote {
        let envelope: NoteEnvelope = try await client.send(
            .post, Self.message(messageID, "notes"), body: NoteBody(html: html, attachToMessage: attachToMessage ? true : nil))
        return envelope.note
    }

    /// Only the author may change a note.
    public func updateNote(messageID: String, noteID: String, html: String) async throws -> ConversationNote {
        let envelope: NoteEnvelope = try await client.send(
            .patch, Self.message(messageID, "notes", noteID), body: NoteBody(html: html, attachToMessage: nil), idempotent: true)
        return envelope.note
    }

    public func deleteNote(messageID: String, noteID: String) async throws {
        _ = try await client.perform(.delete, Self.message(messageID, "notes", noteID))
    }

    // MARK: Unsubscribe

    /// With `previewOnly` the server only reports how many past messages `unsubscribeAndTrash` would move to Trash.
    public func unsubscribe(
        messageID: String, action: UnsubscribeAction? = nil, previewOnly: Bool = false
    ) async throws -> UnsubscribeResult {
        try await client.send(
            .post, Self.message(messageID, "unsubscribe"),
            body: UnsubscribeBody(action: action, previewOnly: previewOnly ? true : nil), idempotent: previewOnly)
    }

    // MARK: Sender details

    public func authentication(messageID: String) async throws -> MessageAuthenticationResult {
        try await client.get(Self.message(messageID, "authentication"))
    }

    /// The sender's BIMI logo (SVG). Nil when there is none (server answers 404). Show it only inside an image view.
    public func bimiLogo(messageID: String) async throws -> Data? {
        do {
            return try await client.perform(.get, Self.message(messageID, "bimi-logo")).body
        } catch APIError.notFound {
            return nil
        }
    }

    // MARK: Open tracking

    /// Nil for a received message or when tracking was off.
    public func opens(messageID: String) async throws -> MessageTrackingSummary? {
        let envelope: TrackingEnvelope = try await client.get(Self.message(messageID, "opens"))
        return envelope.tracking
    }

    // MARK: Save to Drive

    /// Needs the `drive` scope as well. Saving twice returns the existing item (`alreadySaved`).
    public func saveToDrive(messageID: String, attachmentID: String) async throws -> SaveToDriveResult {
        let response = try await client.perform(
            .post, Self.message(messageID, "attachments", attachmentID, "save-to-drive"), idempotent: true)
        return try client.decode(response)
    }
}

// MARK: Request and response envelopes

private struct SnoozeBody: Encodable { let snoozedUntil: Date }
private struct RescheduleBody: Encodable { let scheduledAt: Date }
private struct RescheduleResult: Decodable { let scheduledAt: Date? }
private struct ArmFollowUpBody: Encodable { let messageId: String; let days: Int }
private struct DaysBody: Encodable { let days: Int }
private struct FollowUpAction: Encodable { let action: String; let days: Int? }
private struct NoteBody: Encodable { let html: String; let attachToMessage: Bool? }
private struct UnsubscribeBody: Encodable { let action: UnsubscribeAction?; let previewOnly: Bool? }

private struct CountsEnvelope: Decodable { let counts: MessageCounts }
private struct FollowUpsEnvelope: Decodable { let followUps: [DueFollowUp] }
private struct FollowUpEnvelope: Decodable { let followUp: FollowUp }
private struct TemplatesEnvelope: Decodable { let templates: [MessageTemplate] }
private struct TemplateEnvelope: Decodable { let template: MessageTemplate }
private struct NotesEnvelope: Decodable { let notes: [ConversationNote] }
private struct NoteEnvelope: Decodable { let note: ConversationNote }
private struct TrackingEnvelope: Decodable { let tracking: MessageTrackingSummary? }
