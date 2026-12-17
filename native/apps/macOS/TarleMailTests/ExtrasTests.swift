import Foundation
import Testing
import TMFeatures
import TMModel
import TMServerAPI
@testable import TarleMail

/// The Tarle Mail extras of the Mac app on top of the fake server (plans/01 M6.1 to M6.5, M6.3): the wiring of the
/// window to the shared runners and models, not the views.
@MainActor
@Suite("Tarle Mail extras")
struct ExtrasTests {
    private let context = CommandContext(openCompose: { _ in }, openSettings: {})

    private func window(
        selecting selection: MailSelection = .allInboxes, dueFollowUp: Bool = false
    ) async throws -> (MailWindowModel, AccountSession) {
        let (app, session) = try await signedInApp(dueFollowUp: dueFollowUp)
        let model = MailWindowModel(environment: app.environment)
        model.attach(to: session, restoring: selection)
        let list = try #require(model.list)
        _ = await eventually { list.state != .loading }
        return (model, session)
    }

    // MARK: Snooze (M6.1)

    @Test func snoozeFromTheMenuSendsTheRequestAndTheSnoozedListShowsTheMessage() async throws {
        let (model, session) = try await window(selecting: .mailbox("mb1~inbox"))
        _ = await eventually { model.list?.rows.contains { $0.id == "m1" } == true }
        #expect(model.snoozeAvailability() == .disabled(ActionPresentation.explanation(of: .nothingSelected)))

        model.list?.selectedIDs = ["m1"]
        #expect(model.snoozeAvailability().isEnabled)
        let date = Date.now.addingTimeInterval(3 * 3600)
        model.snooze(until: date)

        // The server has the message in its snoozed view, until the date picked.
        #expect(await eventually {
            try await session.services.api.mailExtras.list(view: .snoozed).messages.map(\.id) == ["m1"]
        })
        let snoozed = try await session.services.api.mailExtras.list(view: .snoozed).messages
        let until = try #require(snoozed.first?.snoozedUntil)
        #expect(abs(until.timeIntervalSince(date)) < 2)
        #expect(await eventually { model.notice?.undo != nil })

        // The Snoozed favorite lists it, and its only action is Unsnooze.
        model.select(.snoozed)
        #expect(await eventually { model.list?.rows.map(\.id) == ["m1"] })
        #expect(model.isSnoozedList)
        model.list?.selectedIDs = ["m1"]
        #expect(model.unsnoozeAvailability().isEnabled)
        #expect(!model.snoozeAvailability().isEnabled)
        model.unsnooze()
        #expect(await eventually { try await session.services.api.mailExtras.list(view: .snoozed).messages.isEmpty })
        #expect(await eventually { model.list?.rows.isEmpty == true })
    }

    @Test func theUndoOfTheNoticeTakesTheSnoozeBack() async throws {
        let (model, session) = try await window(selecting: .mailbox("mb1~inbox"))
        _ = await eventually { model.list?.rows.contains { $0.id == "m3" } == true }
        model.list?.selectedIDs = ["m3"]
        model.snooze(until: .now.addingTimeInterval(7200))
        #expect(await eventually { model.notice?.undo != nil })
        let undo = try #require(model.notice?.undo)
        undo()
        #expect(await eventually { try await session.services.api.mailExtras.list(view: .snoozed).messages.isEmpty })
    }

    @Test func snoozeIsDisabledWhereItCannotWork() async throws {
        let (model, _) = try await window(selecting: .mailbox("mb2~inbox"))
        _ = await eventually { model.list?.rows.contains { $0.id == "s1" } == true }
        model.list?.selectedIDs = ["s1"]
        // A read-only mailbox: the reason is the permission, the same words as the other actions.
        #expect(model.snoozeAvailability() == .disabled(ActionPresentation.explanation(of: .noPermission(.readOnly))))
        model.snooze(until: .now.addingTimeInterval(3600))
        #expect(model.notice == nil)

        model.showContacts()
        #expect(model.snoozeAvailability() == .disabled(ActionPresentation.explanation(of: .notAvailableHere)))
    }

    @Test func theDatePickerPopoverStatesStayWithTheModel() async throws {
        let (model, _) = try await window()
        #expect(!model.isPickingSnoozeDate)
        model.beginPickingSnoozeDate(ids: ["m1"])
        #expect(model.isPickingSnoozeDate)
        #expect(model.snoozeTargetIDs == ["m1"])
    }

    // MARK: Follow-ups (M6.2)

    @Test func dueFollowUpsLoadOnAllInboxesAndCanBeRemindedAgainOrDismissed() async throws {
        let (model, session) = try await window(dueFollowUp: true)
        let followUps = try #require(model.followUps)
        await model.loadFollowUps()
        #expect(followUps.items.map(\.id) == ["fu-1"])
        #expect(followUps.items.first?.messageId == "m5")

        model.remindAgain(try #require(followUps.items.first), days: FollowUpChoice.threeDays.rawValue)
        #expect(await eventually { followUps.items.isEmpty })
        #expect(model.notice?.isError == false)
        #expect(try await session.services.api.mailExtras.followUps().isEmpty)
    }

    @Test func dismissRemovesTheReminderFromTheSection() async throws {
        let (model, _) = try await window(dueFollowUp: true)
        let followUps = try #require(model.followUps)
        await model.loadFollowUps()
        model.dismiss(try #require(followUps.items.first))
        #expect(await eventually { followUps.items.isEmpty })
    }

    @Test func theSectionBelongsToAllInboxesOnly() async throws {
        let (model, _) = try await window(selecting: .mailbox("mb1~inbox"), dueFollowUp: true)
        await model.loadFollowUps()
        #expect(model.followUps?.items.isEmpty == true)
    }

    @Test func remindIfNoReplyWorksOnSentMessagesOnly() async throws {
        let (model, _) = try await window(selecting: .mailbox("mb1~inbox"))
        _ = await eventually { model.list?.rows.contains { $0.id == "m1" } == true }
        model.list?.selectedIDs = ["m1"]
        await model.reader?.open(emailId: "m1")
        #expect(model.followUpAvailability() == .disabled(String(localized: "Reminders work on messages you sent.")))

        model.select(.mailbox("mb1~sent"))
        _ = await eventually { model.list?.rows.contains { $0.id == "m5" } == true }
        model.list?.selectedIDs = ["m5"]
        await model.reader?.open(emailId: "m5")
        #expect(model.openMessageIsSent)
        #expect(model.followUpAvailability().isEnabled)
        model.remind(.oneWeek)
        #expect(await eventually { model.notice?.message == String(localized: "Reminder set") })
    }

    // MARK: Templates (M6.3)

    @Test func templatesComeFromTheServerAndInsertAsText() async throws {
        let (_, session) = try await window()
        let model = TemplatesModel(session: session)
        await model.loadable.load()
        let template = try #require(model.loadable.value?.first)
        #expect(template.subject == "Thanks")
        #expect(String(template.insertedText.characters).contains("Thanks for your message."))

        #expect(await model.create(title: "Hello", html: "<p>Hello there</p>", text: "Hello there"))
        #expect(model.loadable.value?.map(\.subject) == ["Thanks", "Hello"])
    }

    // MARK: Notes (M6.4)

    @Test func theNotesInspectorFollowsTheCommandAndTheSelection() async throws {
        let (model, _) = try await window(selecting: .mailbox("mb1~inbox"))
        _ = await eventually { model.list?.rows.contains { $0.id == "m1" } == true }
        #expect(!model.isEnabled(.toggleNotes))
        model.run(.toggleNotes, in: context)
        #expect(!model.isNotesShown)

        model.list?.selectedIDs = ["m1"]
        #expect(model.isEnabled(.toggleNotes))
        model.run(.toggleNotes, in: context)
        #expect(model.isNotesShown)
        model.run(.toggleNotes, in: context)
        #expect(!model.isNotesShown)
    }

    @Test func notesAreListedAddedEditedAndDeleted() async throws {
        let (_, session) = try await window()
        let notes = NotesModel(session: session, messageID: "m1")
        await notes.load()
        #expect(notes.state == .loaded)
        #expect(notes.notes.isEmpty)

        #expect(await notes.add(text: "Call back <today>"))
        let note = try #require(notes.notes.first)
        #expect(NotesModel.displayHTML(of: note).contains("Call back"))
        #expect(!NotesModel.displayHTML(of: note).contains("<today>"))

        // Any message of the conversation addresses the same notes.
        let again = NotesModel(session: session, messageID: "m1")
        await again.load()
        #expect(again.notes.map(\.id) == [note.id])

        #expect(await again.update(note, text: "Called"))
        #expect(again.notes.first?.html.contains("Called") == true)
        await again.delete(note)
        #expect(again.notes.isEmpty)
    }

    // MARK: Sender info and unsubscribe (M6.5)

    @Test func senderInfoGivesTheVerdictTheLogoAndTheOpens() async throws {
        let (_, session) = try await window()
        let verified = SenderInfoModel(session: session, messageID: "m1")
        await verified.load()
        #expect(verified.state == .loaded)
        guard case .available(let authentication)? = verified.authentication else {
            Issue.record("m1 should have sender checks")
            return
        }
        #expect(SenderVerdict(authentication) == .verified)
        #expect(verified.logo != nil)

        let failing = SenderInfoModel(session: session, messageID: "m2")
        await failing.load()
        guard case .available(let failed)? = failing.authentication else {
            Issue.record("m2 should have sender checks")
            return
        }
        #expect(SenderVerdict(failed) == .failed)
        #expect(SenderVerdict(failed).tone == .bad)

        let sent = SenderInfoModel(session: session, messageID: "m5")
        await sent.load()
        #expect(sent.authentication == .unavailable(reason: "outbound"))
        #expect(sent.tracking?.openCount == 1)
    }

    @Test func unsubscribeIsOfferedOnlyWhereTheServerOffersItAndOffersToTrash() async throws {
        let (_, session) = try await window()
        let none = UnsubscribeModel(session: session, messageID: "m1")
        await none.check()
        #expect(none.availability == .unavailable)

        let newsletter = UnsubscribeModel(session: session, messageID: "m2")
        await newsletter.check()
        #expect(newsletter.availability == .available(sender: "Newsletter", count: 2))
        #expect(await newsletter.unsubscribe(andTrash: true) == .done(trashed: 2))
        #expect(newsletter.availability == .unavailable)
    }
}
