import Foundation
import TMNetworking
import TMServerAPI
import Testing

// Mail extras (`mail:extras`): snooze, lists and counts, scheduled send, follow-ups, templates, notes, unsubscribe,
// sender details and save-to-Drive, against the fixtures of docs/native-test-fixtures.md.

@Suite("Contract.mailExtras", .tags(.contract), .serialized, .enabled(if: ContractEnvironment.isConfigured, ContractEnvironment.skipMessage))
struct ContractMailExtrasTests {
    private let environment: ContractEnvironment
    private let api: MailExtrasAPI
    private let mailbox: String
    private let address: String

    init() async throws {
        environment = try ContractEnvironment.required()
        api = try await ContractSession.shared.client(.user).mailExtras
        mailbox = try environment.value("TM_USER_MAILBOX_ID")
        address = try environment.value("TM_USER_EMAIL")
    }

    private var inTwoDays: Date { .now.addingTimeInterval(2 * 86_400) }

    // MARK: Snooze, lists and counts

    @Test func snoozedListHoldsTheFixtureMessageAndSnoozeCanBeRepeated() async throws {
        let snoozed = try environment.value("TM_SNOOZED_MESSAGE_ID")
        let page = try await api.list(view: .snoozed, query: MessageListQuery(mailboxID: mailbox))
        let row = try #require(page.messages.first { $0.id == snoozed })
        #expect(row.snoozedUntil != nil && row.mailboxId == mailbox)
        #expect(page.total == page.messages.count && page.offset == 0)

        try await api.clearSnooze(messageID: snoozed)
        #expect(try await api.list(view: .snoozed).messages.contains { $0.id == snoozed } == false)
        try await api.snooze(messageID: snoozed, until: inTwoDays)
        #expect(try await api.list(view: .snoozed).messages.contains { $0.id == snoozed })
    }

    @Test func scheduledListHoldsTheFixtureMessage() async throws {
        let scheduled = try environment.value("TM_SCHEDULED_MESSAGE_ID")
        let viaView = try await api.list(view: .scheduled, query: MessageListQuery(limit: 100))
        let viaRoute = try await api.scheduled(query: MessageListQuery(limit: 100))
        let row = try #require(viaRoute.messages.first { $0.id == scheduled })
        #expect(row.scheduledAt.map { $0 > .now } == true)
        #expect(viaView.messages.map(\.id).contains(scheduled))
    }

    @Test func countsCoverTheFolders() async throws {
        let all = try await api.counts()
        #expect(all.folders.inbox.total > 0)
        #expect(all.folders.snoozed.total >= 1 && all.folders.scheduled.total >= 1)
        #expect(all.mailboxes.contains { $0.mailboxId == mailbox })
        let one = try await api.counts(mailboxID: mailbox)
        #expect(one.mailboxes.map(\.mailboxId) == [mailbox])
        #expect(Set(one.customFolders.keys).count == 6)
    }

    @Test func aMailboxOfAnotherAccountIsNotFound() async throws {
        let other = try environment.value("TM_DRIVE_MAILBOX_ID")
        await #expect(throws: APIError.notFound(message: "Mailbox not found")) { _ = try await api.counts(mailboxID: other) }
        await #expect(throws: APIError.notFound(message: "Mailbox not found")) {
            _ = try await api.list(view: .snoozed, query: MessageListQuery(mailboxID: other))
        }
    }

    // MARK: Scheduled send

    /// Scheduled from a shared mailbox: cancelling returns the message to Drafts, and the 500-message mailbox of the
    /// user must keep its count (`ContractJMAPTests` compares it).
    @Test func aMessageCanBeScheduledRescheduledAndCancelled() async throws {
        let shared = try environment.value("TM_SHARED_FULL_ACCESS_ID")
        let sharedAddress = try environment.value("TM_SHARED_FULL_ACCESS_ADDRESS")
        let when = inTwoDays.addingTimeInterval(3_600)
        let result = try await api.schedule(
            ScheduledSend(
                from: sharedAddress, to: ["recipient@contract.native.test"], subject: uniqueName("scheduled"), text: "Contract body",
                mailboxID: shared, scheduledAt: when))
        #expect(result.scheduled)
        #expect(abs((result.scheduledAt ?? .distantPast).timeIntervalSince(when)) < 1)
        let listed = try await api.scheduled(query: MessageListQuery(mailboxID: shared, limit: 100))
        #expect(listed.messages.contains { $0.id == result.messageId })

        let later = when.addingTimeInterval(86_400)
        let stored = try await api.reschedule(messageID: result.messageId, to: later)
        #expect(abs((stored ?? .distantPast).timeIntervalSince(later)) < 1)

        try await api.cancelSchedule(messageID: result.messageId)
        #expect(try await api.scheduled(query: MessageListQuery(mailboxID: shared, limit: 100)).messages.contains { $0.id == result.messageId } == false)
        // Cancelled, so nothing is queued any more.
        let conflict = await #expect(throws: APIError.self) { try await api.reschedule(messageID: result.messageId, to: later) }
        #expect(conflict == .conflict(message: "This message is not scheduled", code: nil))
    }

    @Test func schedulingInThePastOrWithoutATimeIsRejected() async throws {
        let past = await #expect(throws: APIError.self) {
            _ = try await api.schedule(
                ScheduledSend(
                    from: address, to: ["recipient@contract.native.test"], subject: "Past", text: "x", mailboxID: mailbox,
                    scheduledAt: .now.addingTimeInterval(-3_600)))
        }
        #expect(past.isBadRequest)
        let key = try await ContractSession.shared.key(.user)
        // A device key may only schedule, so a send without `scheduledAt` is refused.
        let immediate = try await raw(
            "POST", "api/v1/send", key: key,
            body: #"{"from":"\#(address)","to":["recipient@contract.native.test"],"subject":"Now","text":"x","mailboxId":"\#(mailbox)"}"#)
        #expect(immediate.status == 403)
        let empty = try await raw("POST", "api/v1/send", key: key, body: #"{"scheduledAt":"2099-01-01T00:00:00Z"}"#)
        #expect(empty.status == 400)
    }

    @Test func aReadOnlySharedMailboxCannotScheduleAndSendNowNeedsAQueuedMessage() async throws {
        let shared = try environment.value("TM_SHARED_READ_ONLY_ID")
        let sharedAddress = try environment.value("TM_SHARED_READ_ONLY_ADDRESS")
        let error = await #expect(throws: APIError.self) {
            _ = try await api.schedule(
                ScheduledSend(
                    from: sharedAddress, to: ["recipient@contract.native.test"], subject: "No", text: "x", mailboxID: shared,
                    scheduledAt: inTwoDays))
        }
        #expect(error.isForbidden, "expected 403, got \(String(describing: error))")
        await #expect(throws: APIError.notFound(message: "Message not found")) { try await api.sendNow(messageID: "nfx-does-not-exist") }
    }

    // MARK: Follow-ups

    @Test func followUpsListAndRejectWhatIsNotAReminder() async throws {
        let due = try await api.followUps(mailboxID: mailbox)
        #expect(due.allSatisfy { $0.mailboxId == mailbox })
        let snoozed = try environment.value("TM_SNOOZED_MESSAGE_ID")
        // The fixture message is received mail; only sent messages carry a reminder.
        let received = await #expect(throws: APIError.self) { _ = try await api.setFollowUp(messageID: snoozed, days: 3) }
        #expect(received.isBadRequest)
        let delay = await #expect(throws: APIError.self) { _ = try await api.armFollowUp(messageID: snoozed, days: 0) }
        #expect(delay.isBadRequest)
        let unknown = await #expect(throws: APIError.self) { _ = try await api.armFollowUp(messageID: "nfx-does-not-exist", days: 3) }
        #expect(unknown.isNotFound)
        let missing = await #expect(throws: APIError.self) { try await api.dismissFollowUp(id: "nfx-does-not-exist") }
        #expect(missing.isNotFound)
    }

    // MARK: Templates

    @Test func fixtureTemplatesAreListedAndOneCanBeCreatedChangedAndDeleted() async throws {
        let fixtureIDs = try environment.value("TM_TEMPLATE_IDS").split(separator: ",").map(String.init)
        let listed = try await api.templates()
        for id in fixtureIDs { #expect(listed.contains { $0.id == id }, "fixture template \(id)") }

        let title = uniqueName("template")
        let created = try await api.createTemplate(NewTemplate(mailboxID: mailbox, from: address, title: title, text: "Hello"))
        #expect(created.subject == title && created.textBody == "Hello")
        let updated = try await api.updateTemplate(id: created.id, TemplateUpdate(text: "Changed"))
        #expect(updated.subject == title && updated.textBody == "Changed")
        try await api.deleteTemplate(id: created.id)
        #expect(try await api.templates().contains { $0.id == created.id } == false)
    }

    @Test func templatesNeedATitleAndContentAndKnowTheirOwner() async throws {
        let blank = await #expect(throws: APIError.self) {
            _ = try await api.createTemplate(NewTemplate(mailboxID: mailbox, from: address, title: "  ", text: ""))
        }
        #expect(blank.isBadRequest)
        let unknown = await #expect(throws: APIError.self) { _ = try await api.updateTemplate(id: "nfx-does-not-exist", TemplateUpdate(title: "x")) }
        #expect(unknown.isNotFound)
    }

    // MARK: Notes

    @Test func aNoteIsAddedChangedAndDeleted() async throws {
        let message = try environment.value("TM_SNOOZED_MESSAGE_ID")
        let note = try await api.addNote(messageID: message, html: "<p>Contract note</p>")
        #expect(note.html.contains("Contract note") && note.canEdit && note.canDelete)
        #expect(try await api.notes(messageID: message).contains { $0.id == note.id })
        let edited = try await api.updateNote(messageID: message, noteID: note.id, html: "<p>Edited note</p>")
        #expect(edited.html.contains("Edited note"))
        try await api.deleteNote(messageID: message, noteID: note.id)
        #expect(try await api.notes(messageID: message).contains { $0.id == note.id } == false)
    }

    @Test func notesRejectEmptyTextAndUnknownIDs() async throws {
        let message = try environment.value("TM_SNOOZED_MESSAGE_ID")
        let empty = await #expect(throws: APIError.self) { _ = try await api.addNote(messageID: message, html: "   ") }
        #expect(empty.isBadRequest)
        let unknownNote = await #expect(throws: APIError.self) { _ = try await api.updateNote(messageID: message, noteID: "nfx-none", html: "<p>x</p>") }
        #expect(unknownNote.isNotFound)
        let unknownMessage = await #expect(throws: APIError.self) { _ = try await api.notes(messageID: "nfx-does-not-exist") }
        #expect(unknownMessage.isNotFound)
    }

    // MARK: Message details

    @Test func senderDetailsAndTrackingDecodeForAReceivedMessage() async throws {
        let message = try environment.value("TM_SNOOZED_MESSAGE_ID")
        _ = try await api.authentication(messageID: message)
        #expect(try await api.opens(messageID: message) == nil)
        #expect(try await api.bimiLogo(messageID: message) == nil)
    }

    @Test func unsubscribeKnowsWhatIsMissing() async throws {
        let preview = try await api.unsubscribe(
            messageID: try environment.value("TM_SNOOZED_MESSAGE_ID"), action: .unsubscribeAndTrash, previewOnly: true)
        #expect(preview.ok && (preview.preview?.count ?? -1) >= 0)
        let unknown = await #expect(throws: APIError.self) { _ = try await api.unsubscribe(messageID: "nfx-does-not-exist") }
        #expect(unknown.isNotFound)
    }

    @Test func savingAnUnknownAttachmentToDriveIsNotFound() async throws {
        let message = try environment.value("TM_SNOOZED_MESSAGE_ID")
        let driveApi = try await ContractSession.shared.client(.user).mailExtras
        let error = await #expect(throws: APIError.self) { _ = try await driveApi.saveToDrive(messageID: message, attachmentID: "nfx-no-attachment") }
        #expect(error.isNotFound)
    }

    @Test func saveToDriveNeedsTheDriveScope() async throws {
        let message = try environment.value("TM_SNOOZED_MESSAGE_ID")
        let noDrive = try await ContractSession.shared.client(.noDrive).mailExtras
        await #expect(throws: APIError.forbidden(message: "Forbidden")) { _ = try await noDrive.saveToDrive(messageID: message, attachmentID: "nfx-x") }
    }

    // MARK: 401 and 403

    @Test func everyRouteWithAnUnknownKeyIsUnauthorized() async throws {
        try await expectUnauthorized { try await $0.mailExtras.counts() }
        try await expectUnauthorized { try await $0.mailExtras.list(view: .snoozed) }
        try await expectUnauthorized { try await $0.mailExtras.templates() }
        try await expectUnauthorized { try await $0.mailExtras.followUps() }
        try await expectUnauthorized { try await $0.mailExtras.notes(messageID: "m") }
        try await expectUnauthorized { try await $0.mailExtras.snooze(messageID: "m", until: .now.addingTimeInterval(3_600)) }
        try await expectUnauthorized { try await $0.mailExtras.cancelSchedule(messageID: "m") }
    }

    @Test func everyRouteWithoutTheScopeIsForbidden() async throws {
        try await expectForbidden { try await $0.mailExtras.counts() }
        try await expectForbidden { try await $0.mailExtras.list(view: .scheduled) }
        try await expectForbidden { try await $0.mailExtras.scheduled() }
        try await expectForbidden { try await $0.mailExtras.templates() }
        try await expectForbidden { try await $0.mailExtras.followUps() }
        try await expectForbidden { try await $0.mailExtras.notes(messageID: "m") }
        try await expectForbidden { try await $0.mailExtras.snooze(messageID: "m", until: .now.addingTimeInterval(3_600)) }
        try await expectForbidden { try await $0.mailExtras.authentication(messageID: "m") }
    }
}
