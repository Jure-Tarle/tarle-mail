import Foundation
import Testing
import TMJMAP
import TMModel
import TMServerAPI
@testable import TMFeatures

/// A draft that another device saved meanwhile (plans/01 M5.3, plans/02 I5.3): the composer notices it, holds back
/// its saves and its send, and applies the user's choice.
@MainActor
struct ComposerConflictTests {
    private let messageId = "keep@example.com"

    private func fixture() async throws -> Fixture {
        try await Fixture.make(profile: profileJSON(sharedPermission: "send_on_behalf"))
    }

    private func saved(_ f: Fixture, emailId: String = "srv9") -> Draft {
        Draft(
            emailId: emailId, identityId: jureIdentity.id, to: [EmailAddress(email: "bob@example.com")], subject: "Mine",
            textBody: "my text", htmlBody: "<p>my text</p>", messageId: messageId, updatedAt: f.clock.now)
    }

    private func composer(_ f: Fixture, _ draft: Draft) async -> ComposerModel {
        let model = ComposerModel(
            session: f.session, mode: .resume(draft), undoDelay: .zero, autosaveInterval: .seconds(5), now: f.clock.closure,
            sleep: neverSleep, dateText: { _ in "DATE" })
        await model.prepare()
        return model
    }

    /// The server holds a draft with the same Message-ID under another id, saved from another device.
    private func otherDevice(_ f: Fixture, id: String = "srv10", subject: String = "Theirs") {
        var summary = email(id, in: draftsId, at: 500, keywords: [.draft, .seen], subject: subject, from: jureAddress, to: "carol@example.com")
        summary.from = [EmailAddress(email: jureAddress)]
        var other = detail(summary, html: "<p>their text</p>", text: "their text", messageId: [messageId], references: ["r@x"], cc: [EmailAddress(email: "cc@example.com")])
        other.attachments = [Attachment(blobId: BlobRef(kind: .attachment, id: "b1"), name: "their.pdf", type: "application/pdf", size: 10)]
        f.backend.setDetail(other)
        f.backend.setSearch([summary])
    }

    // MARK: Detection

    @Test func aDraftFromAnotherDeviceIsFoundWhenTheComposerOpens() async throws {
        let f = try await fixture()
        otherDevice(f)
        let model = await composer(f, saved(f))
        let conflict = try #require(model.conflict)
        #expect(conflict.other.emailId == "srv10" && conflict.other.subject == "Theirs")
        #expect(conflict.other.textBody == "their text" && conflict.other.htmlBody == "<p>their text</p>")
        #expect(conflict.other.to == [EmailAddress(email: "carol@example.com")] && conflict.other.cc.map(\.email) == ["cc@example.com"])
        #expect(conflict.other.identityId == jureIdentity.id && conflict.other.references == ["r@x"])
        #expect(conflict.other.attachments.map(\.name) == ["their.pdf"])
        #expect(conflict.savedAt == baseDate.addingTimeInterval(500))
        // The lookup is by Message-ID.
        let filter = try #require(f.backend.filters.last)
        #expect(conditions(of: filter).map(\.condition) == [.messageID(messageId)])
        #expect(!model.canSend)
        // Mine is untouched until the user chooses.
        #expect(model.subject == "Mine")
    }

    @Test func noConflictWhenTheSavedCopyIsStillThere() async throws {
        let f = try await fixture()
        otherDevice(f, id: "srv9")
        let model = await composer(f, saved(f))
        #expect(model.conflict == nil)
    }

    @Test func noConflictWhenNothingElseHasTheMessageID() async throws {
        let f = try await fixture()
        f.backend.setSearch([])
        let model = await composer(f, saved(f))
        #expect(model.conflict == nil)
    }

    @Test func noConflictOnAMessageThatIsNotADraft() async throws {
        let f = try await fixture()
        otherDevice(f)
        // The same Message-ID in the Sent folder: the draft was sent, which is no editing conflict.
        f.backend.setSearch([email("srv10", in: sentId, at: 500)])
        let model = await composer(f, saved(f))
        #expect(model.conflict == nil)
    }

    @Test func aFailedLookupFindsNoConflictAndDoesNotBlock() async throws {
        let f = try await fixture()
        f.backend.setSearch([], error: JMAPError.http(.transport(.notConnectedToInternet)))
        let model = await composer(f, saved(f))
        #expect(model.conflict == nil)
        model.subject = "Edited"
        #expect(model.canSend)
        await model.autosaveIfNeeded()
        await f.session.services.outbox.process()
        #expect(f.service.drafts.count == 1)
    }

    @Test func aNewComposerWithoutAServerCopyNeverLooks() async throws {
        let f = try await fixture()
        otherDevice(f)
        let model = ComposerModel(session: f.session, undoDelay: .zero, now: f.clock.closure, sleep: neverSleep)
        await model.prepare()
        #expect(model.conflict == nil && f.backend.filters.isEmpty)
    }

    @Test func aChangeFromAnotherDeviceIsFoundBeforeTheNextAutosave() async throws {
        let f = try await fixture()
        let model = await composer(f, saved(f))
        #expect(model.conflict == nil)
        model.subject = "Edited"
        await model.autosaveIfNeeded()
        await f.session.services.outbox.process()
        #expect(try await eventually { model.serverDraftEmailID == "srv1" })
        #expect(f.service.drafts.count == 1)

        // Another device replaces the copy this composer saved.
        otherDevice(f, id: "srv20")
        model.subject = "Edited again"
        await model.autosaveIfNeeded()
        #expect(model.conflict?.other.emailId == "srv20")
        await f.session.services.outbox.process()
        // Nothing was saved over it.
        #expect(f.service.drafts.count == 1)
    }

    @Test func copiesThisComposerSavedAreNotForeign() async throws {
        let f = try await fixture()
        let model = await composer(f, saved(f))
        model.subject = "Edited"
        await model.autosaveIfNeeded()
        await f.session.services.outbox.process()
        #expect(try await eventually { model.serverDraftEmailID == "srv1" })
        model.subject = "Edited twice"
        await model.autosaveIfNeeded()
        await f.session.services.outbox.process()
        #expect(try await eventually { model.makeDraft()?.emailId == "srv2" })

        // A replica that still answers with the first copy is no other device.
        var old = email("srv1", in: draftsId, at: 400, keywords: [.draft])
        old.threadId = "t"
        f.backend.setSearch([old])
        model.subject = "Edited thrice"
        await model.autosaveIfNeeded()
        #expect(model.conflict == nil)
    }

    // MARK: Holding back

    @Test func untilTheUserChoosesNothingIsSavedOrSent() async throws {
        let f = try await fixture()
        otherDevice(f)
        let model = await composer(f, saved(f))
        model.subject = "Edited"
        await model.autosaveIfNeeded()
        await model.send()
        await f.session.services.outbox.process()
        #expect(f.service.drafts.isEmpty && f.service.submissions.isEmpty)
        #expect(model.sendState == .editing && model.conflict != nil)
        #expect(try await f.store.outbox().isEmpty)
    }

    // MARK: Choices

    @Test func keepingMineSavesOverTheOtherVersion() async throws {
        let f = try await fixture()
        otherDevice(f)
        let model = await composer(f, saved(f))
        await model.resolveConflict(.keepMine)
        #expect(model.conflict == nil && model.subject == "Mine")
        await f.session.services.outbox.process()
        // Saved at once although nothing was edited, and it replaces the other device's copy.
        let first = try #require(f.service.drafts.first)
        #expect(f.service.drafts.count == 1 && first.destroying == ["srv10"])
        #expect(first.draft.subject == "Mine" && first.messageId == messageId)
        #expect(try await eventually { model.canSend })
    }

    @Test func loadingTheirsReplacesTheContentWithoutSaving() async throws {
        let f = try await fixture()
        otherDevice(f)
        let model = await composer(f, saved(f))
        await model.resolveConflict(.loadTheirs)
        #expect(model.conflict == nil)
        #expect(model.subject == "Theirs" && model.htmlBody == "<p>their text</p>" && model.textBody == "their text")
        #expect(model.to.map(\.address.email) == ["carol@example.com"] && model.cc.map(\.address.email) == ["cc@example.com"])
        #expect(model.attachments.map(\.name) == ["their.pdf"])
        #expect(model.serverDraftEmailID == "srv10")
        await model.autosaveIfNeeded()
        await f.session.services.outbox.process()
        #expect(f.service.drafts.isEmpty)

        // Editing later saves over their copy, which is now this composer's base.
        model.subject = "Theirs, edited"
        await model.autosaveIfNeeded()
        await f.session.services.outbox.process()
        let first = try #require(f.service.drafts.first)
        #expect(first.destroying == ["srv10"] && first.draft.subject == "Theirs, edited" && first.messageId == messageId)
    }

    @Test func loadingTheirsGivesATextOnlyDraftAnHTMLBody() async throws {
        let f = try await fixture()
        var summary = email("srv10", in: draftsId, at: 500, keywords: [.draft], subject: "Plain")
        summary.from = [EmailAddress(email: "other@elsewhere.test")]
        f.backend.setDetail(detail(summary, html: nil, text: "a < b\nline 2", messageId: [messageId]))
        f.backend.setSearch([summary])
        let model = await composer(f, saved(f))
        await model.resolveConflict(.loadTheirs)
        #expect(model.htmlBody == "<p>a &lt; b<br>line 2</p>" && model.textBody == "a < b\nline 2")
        // A sender that is none of the account's identities leaves the current one.
        #expect(model.selectedIdentityID == jureIdentity.id)
    }

    @Test func resolvingWithoutAConflictDoesNothing() async throws {
        let f = try await fixture()
        let model = await composer(f, saved(f))
        await model.resolveConflict(.loadTheirs)
        #expect(model.subject == "Mine")
        await model.resolveConflict(.keepMine)
        await f.session.services.outbox.process()
        #expect(f.service.drafts.isEmpty)
    }
}
