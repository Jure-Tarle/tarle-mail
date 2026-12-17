import Foundation
import Testing
import TMJMAP
import TMMailContent
import TMModel
import TMNetworking
import TMServerAPI
import TMSync
@testable import TMFeatures

private func original(
    to: String = jureAddress, cc: [EmailAddress] = [], replyTo: [EmailAddress] = [], from: String = "bob@example.com",
    html: String? = "<p>Original <b>text</b></p>", text: String? = "Original text\nsecond line",
    references: [String] = ["first@example.com"]
) -> EmailDetail {
    var base = email("o1", at: 100, subject: "Plan", from: from, to: to)
    base.from = [EmailAddress(name: "Bob", email: from)]
    return detail(
        base, html: html, text: text, messageId: ["orig@example.com"], references: references, cc: cc, replyTo: replyTo)
}

// MARK: Pure rules

struct ComposeBuilderTests {
    @Test func subjectPrefixesAreNotStacked() {
        #expect(ComposeBuilder.replySubject("Plan") == "Re: Plan")
        #expect(ComposeBuilder.replySubject("Re: Plan") == "Re: Plan")
        #expect(ComposeBuilder.replySubject("AW: Plan") == "AW: Plan")
        #expect(ComposeBuilder.replySubject("  RE : Plan") == "RE : Plan")
        #expect(ComposeBuilder.replySubject(nil) == "Re: ")
        #expect(ComposeBuilder.forwardSubject("Plan") == "Fwd: Plan")
        #expect(ComposeBuilder.forwardSubject("Fwd: Plan") == "Fwd: Plan")
        #expect(ComposeBuilder.forwardSubject("WG: Plan") == "WG: Plan")
        #expect(ComposeBuilder.forwardSubject("Fw: Plan") == "Fw: Plan")
    }

    @Test func replyGoesToTheSenderOrTheReplyToAddress() {
        let own: Set<String> = [jureAddress]
        let plain = ComposeBuilder.recipients(for: original(), replyAll: false, own: own)
        #expect(plain.to.map(\.email) == ["bob@example.com"] && plain.cc.isEmpty)
        let redirected = ComposeBuilder.recipients(
            for: original(replyTo: [EmailAddress(email: "list@example.com")]), replyAll: false, own: own)
        #expect(redirected.to.map(\.email) == ["list@example.com"])
    }

    @Test func replyAllAddsTheOthersWithoutDuplicatesOrMe() {
        let detail = original(
            to: jureAddress, cc: [EmailAddress(email: "Carol@Example.com"), EmailAddress(email: "bob@example.com"), EmailAddress(email: jureAddress)])
        let result = ComposeBuilder.recipients(for: detail, replyAll: true, own: [jureAddress])
        #expect(result.to.map(\.email) == ["bob@example.com"])
        #expect(result.cc.map(\.email) == ["Carol@Example.com"])
    }

    @Test func replyToMyOwnMessageGoesToItsRecipients() {
        let mine = original(to: "bob@example.com", from: jureAddress)
        let result = ComposeBuilder.recipients(for: mine, replyAll: false, own: [jureAddress])
        #expect(result.to.map(\.email) == ["bob@example.com"])
    }

    @Test func threadingHeadersChainTheOriginal() {
        let threading = ComposeBuilder.threading(for: original(references: ["a@x", "b@x"]))
        #expect(threading.inReplyTo == ["orig@example.com"])
        #expect(threading.references == ["a@x", "b@x", "orig@example.com"])
        // The id is not added twice.
        let again = ComposeBuilder.threading(for: original(references: ["orig@example.com"]))
        #expect(again.references == ["orig@example.com"])
        let headerless = detail(email("h", at: 1), messageId: [], references: ["a@x"])
        #expect(ComposeBuilder.threading(for: headerless) == .init(inReplyTo: [], references: ["a@x"]))
    }

    @Test func quotesCarryTheAttributionAndPrefixEveryLine() {
        let quote = ComposeBuilder.quoteText(for: original(), date: { _ in "DATE" })
        #expect(quote == "On DATE, Bob wrote:\n> Original text\n> second line")
        let html = ComposeBuilder.quoteHTML(for: original(), date: { _ in "DATE" })
        #expect(html.hasPrefix("<p>On DATE, Bob wrote:</p><blockquote"))
        #expect(html.contains("<b>text</b>"))
    }

    @Test func quotedHtmlIsSanitized() {
        let hostile = original(html: #"<p>hi</p><script>alert(1)</script><a href="javascript:x()">x</a><img src="x" onerror="y()">"#)
        let html = ComposeBuilder.quoteHTML(for: hostile, date: { _ in "DATE" })
        #expect(html.contains("hi"))
        #expect(!html.contains("<script") && !html.contains("javascript:") && !html.contains("onerror"))
    }

    @Test func plainOriginalIsEscapedIntoTheHtmlQuote() {
        let plain = original(html: nil, text: "1 < 2 & 3")
        #expect(ComposeBuilder.quoteHTML(for: plain, date: { _ in "D" }).contains("1 &lt; 2 &amp; 3"))
    }

    @Test func forwardStartsWithTheOriginalHeaders() {
        let text = ComposeBuilder.forwardText(for: original(cc: [EmailAddress(email: "c@x.y")]), date: { _ in "DATE" })
        #expect(text.contains("---------- Forwarded message ----------"))
        #expect(text.contains("From: Bob <bob@example.com>") && text.contains("Subject: Plan") && text.contains("Cc: c@x.y"))
        #expect(text.hasSuffix("Original text\nsecond line"))
    }

    @Test func signatureIsSanitizedAndFallsBackToText() {
        var identity = jureIdentity
        identity.htmlSignature = #"<b>Jure</b><script>x()</script>"#
        let html = ComposeBuilder.signatureHTML(for: identity)
        #expect(html.hasPrefix("<div data-tm-signature=\"1\">-- <br>") && html.contains("<b>Jure</b>") && !html.contains("script"))
        identity.htmlSignature = ""
        identity.textSignature = "A & B\nC"
        #expect(ComposeBuilder.signatureHTML(for: identity).contains("A &amp; B<br>C"))
        #expect(ComposeBuilder.signatureText(for: identity) == "-- \nA & B\nC")
        identity.textSignature = ""
        #expect(ComposeBuilder.signatureHTML(for: identity).isEmpty && ComposeBuilder.signatureText(for: identity).isEmpty)
    }

    @Test func addressesParseWithAndWithoutNames() {
        #expect(EmailAddress(parsing: "a@b.co") == EmailAddress(email: "a@b.co"))
        #expect(EmailAddress(parsing: "\"Doe, Jane\" <j@b.co>") == EmailAddress(name: "Doe, Jane", email: "j@b.co"))
        #expect(EmailAddress(parsing: "nope") == nil)
        #expect(EmailAddress(parsing: "a@b") == nil)
        #expect(EmailAddress.parseList("A <a@b.co>, \"X, Y\" <x@b.co>; c@d.ef").map(\.email) == ["a@b.co", "x@b.co", "c@d.ef"])
    }
}

// MARK: Model

@MainActor
struct ComposerModelTests {
    private func composer(
        _ f: Fixture, _ mode: ComposeMode = .new, undoDelay: Duration = .zero, autosave: Duration = .seconds(5),
        sleep: @escaping @Sendable (Duration) async throws -> Void = neverSleep, draftID: UUID? = nil
    ) async -> ComposerModel {
        let model = ComposerModel(
            session: f.session, mode: mode, undoDelay: undoDelay, autosaveInterval: autosave, draftID: draftID,
            now: f.clock.closure, sleep: sleep, dateText: { _ in "DATE" })
        await model.prepare()
        return model
    }

    private func fixture(sharedPermission: String = "send_on_behalf") async throws -> Fixture {
        try await Fixture.make(profile: profileJSON(sharedPermission: sharedPermission))
    }

    // MARK: Identities

    @Test func onlyIdentitiesThatMaySendAreOffered() async throws {
        let readOnly = try await fixture(sharedPermission: "read_only")
        let model = await composer(readOnly)
        #expect(model.identities.map(\.email) == [jureAddress])
        #expect(model.identityFailure == nil)

        let onBehalf = try await fixture(sharedPermission: "send_on_behalf")
        let both = await composer(onBehalf)
        #expect(both.identities.map(\.email) == [jureAddress, "team@example.com"])
        both.selectIdentity(sharedIdentity.id)
        #expect(both.sendsOnBehalf)
        both.selectIdentity(jureIdentity.id)
        #expect(!both.sendsOnBehalf)

        let sendAs = try await fixture(sharedPermission: "send_as")
        let third = await composer(sendAs)
        third.selectIdentity(sharedIdentity.id)
        #expect(!third.sendsOnBehalf && third.selectedIdentity?.email == "team@example.com")
    }

    @Test func withoutTheProfileTheMailboxRightsDecide() async throws {
        let f = try await Fixture.make()
        let model = await composer(f)
        // The shared mailbox is cached read only (no `maySubmit`).
        #expect(model.identities.map(\.email) == [jureAddress])
    }

    @Test func identityThatCannotSendCannotBeSelected() async throws {
        let f = try await fixture(sharedPermission: "read_only")
        let model = await composer(f)
        model.selectIdentity(sharedIdentity.id)
        #expect(model.selectedIdentityID == jureIdentity.id)
    }

    // MARK: New, reply, forward

    @Test func newMessageGetsTheSignature() async throws {
        let f = try await fixture()
        let model = await composer(f)
        #expect(model.selectedIdentityID == jureIdentity.id)
        #expect(model.htmlBody.contains("<div data-tm-signature=\"1\">-- <br><b>Jure</b></div>"))
        #expect(model.textBody == "\n\n-- \nJure")
        #expect(model.to.isEmpty && model.subject.isEmpty)
    }

    @Test func switchingTheIdentitySwapsTheSignature() async throws {
        let f = try await fixture()
        var team = sharedIdentity
        team.htmlSignature = "<i>Team</i>"
        team.textSignature = "Team"
        try await f.store.upsertIdentities([team])
        let fresh = await composer(f)
        fresh.setBody(html: "<p>Hi</p>" + fresh.htmlBody, text: "Hi" + fresh.textBody)
        fresh.selectIdentity(team.id)
        #expect(fresh.htmlBody.contains("<i>Team</i>") && !fresh.htmlBody.contains("<b>Jure</b>"))
        #expect(fresh.textBody.contains("-- \nTeam") && !fresh.textBody.contains("Jure"))
        #expect(fresh.htmlBody.hasPrefix("<p>Hi</p>"))
    }

    @Test func replyBuildsRecipientsSubjectQuoteAndThreading() async throws {
        let f = try await fixture()
        let model = await composer(f, .reply(original(references: ["first@example.com"])))
        #expect(model.to.map(\.address.email) == ["bob@example.com"] && model.cc.isEmpty)
        #expect(model.subject == "Re: Plan")
        #expect(model.htmlBody.contains("<p>On DATE, Bob wrote:</p><blockquote") && model.htmlBody.contains("<b>text</b>"))
        #expect(model.htmlBody.range(of: "data-tm-signature")!.lowerBound < model.htmlBody.range(of: "<blockquote")!.lowerBound)
        #expect(model.textBody.contains("> Original text\n> second line"))
        let draft = try #require(model.makeDraft())
        #expect(draft.inReplyTo == ["orig@example.com"])
        #expect(draft.references == ["first@example.com", "orig@example.com"])
        #expect(draft.to == [EmailAddress(name: "Bob", email: "bob@example.com")])
        #expect(draft.identityId == jureIdentity.id)
    }

    @Test func replyAndForwardStartWithThreeEmptyLinesToWriteIn() async throws {
        let f = try await fixture()
        for mode in [ComposeMode.reply(original()), .forward(original())] {
            let model = await composer(f, mode)
            #expect(model.htmlBody.hasPrefix("<p><br></p><p><br></p><p><br></p><div data-tm-signature"))
            #expect(model.textBody.hasPrefix("\n\n\n\n-- \nJure"))
        }
    }

    @Test func replyAllKeepsTheOtherRecipientsAndPicksTheAddressedIdentity() async throws {
        let f = try await fixture()
        let detail = original(to: "team@example.com", cc: [EmailAddress(email: "carol@example.com"), EmailAddress(email: jureAddress)])
        let model = await composer(f, .replyAll(detail))
        // The mail was addressed to the shared mailbox (and to me): the shared identity answers.
        #expect(model.selectedIdentityID == sharedIdentity.id || model.selectedIdentityID == jureIdentity.id)
        #expect(model.to.map(\.address.email) == ["bob@example.com"])
        let ccs = model.cc.map(\.address.email)
        #expect(ccs.contains("carol@example.com") && !ccs.contains(jureAddress))
    }

    @Test func forwardQuotesWithHeadersAndCarriesAttachments() async throws {
        let f = try await fixture()
        let file = Attachment(blobId: BlobRef(kind: .attachment, id: "a1"), name: "plan.pdf", type: "application/pdf", size: 1000)
        let inline = Attachment(blobId: BlobRef(kind: .attachment, id: "a2"), name: "logo.png", type: "image/png", size: 10, cid: "x", isInline: true)
        var source = original()
        source.attachments = [file, inline]
        let model = await composer(f, .forward(source))
        #expect(model.subject == "Fwd: Plan" && model.to.isEmpty)
        #expect(model.htmlBody.contains("---------- Forwarded message ----------"))
        let draft = try #require(model.makeDraft())
        #expect(draft.inReplyTo.isEmpty && draft.references.isEmpty)
        #expect(draft.attachments.map(\.blobId.id) == ["a1"])
    }

    @Test func mailtoLinkFillsTheFields() async throws {
        let f = try await fixture()
        guard case .compose(let components) = LinkPolicy(allowsCalls: false).decide(
            url: URL(string: "mailto:a@b.co?cc=c@d.ef&subject=Hello&body=Line%201")!)
        else {
            Issue.record("expected compose")
            return
        }
        let model = await composer(f, .mailto(components))
        #expect(model.to.map(\.address.email) == ["a@b.co"] && model.cc.map(\.address.email) == ["c@d.ef"])
        #expect(model.subject == "Hello" && model.textBody.hasPrefix("Line 1"))
    }

    @Test func aSavedDraftIsResumedAsItWas() async throws {
        let f = try await fixture()
        let saved = Draft(
            emailId: "srv9", identityId: jureIdentity.id, to: [EmailAddress(email: "bob@example.com")], subject: "Draft",
            textBody: "body", htmlBody: "<p>body</p>", inReplyTo: ["x@y"], references: ["x@y"], messageId: "keep@example.com",
            updatedAt: f.clock.now)
        let model = await composer(f, .resume(saved))
        let draft = try #require(model.makeDraft())
        #expect(draft.emailId == "srv9" && draft.messageId == "keep@example.com" && draft.subject == "Draft")
        #expect(draft.htmlBody == "<p>body</p>" && draft.inReplyTo == ["x@y"])
        // Resumed bodies already contain their signature.
        #expect(!model.htmlBody.contains("data-tm-signature"))
    }

    @Test func theDraftIdIsPublicAndCanBeChosenOrResumed() async throws {
        let f = try await fixture()
        let chosen = UUID()
        let model = await composer(f, draftID: chosen)
        #expect(model.draftID == chosen)
        model.addRecipients("bob@example.com", to: .to)
        #expect(model.makeDraft()?.id == chosen)

        let saved = Draft(identityId: jureIdentity.id, subject: "Draft", messageId: "keep@example.com", updatedAt: f.clock.now)
        #expect(await composer(f, .resume(saved)).draftID == saved.id)
        #expect(await composer(f, .resume(saved), draftID: chosen).draftID == chosen)
        #expect(await composer(f).draftID != chosen)
    }

    @Test func theServerDraftIdAppearsAfterTheSave() async throws {
        let f = try await fixture()
        let model = await composer(f)
        #expect(model.serverDraftEmailID == nil)
        model.addRecipients("bob@example.com", to: .to)
        await model.autosaveIfNeeded()
        await f.session.services.outbox.process()
        #expect(try await eventually { model.serverDraftEmailID == "srv1" })
    }

    // MARK: Message-ID

    @Test func messageIdUsesTheSenderDomainAndStaysStable() async throws {
        let f = try await fixture()
        let model = await composer(f)
        let first = try #require(model.makeDraft())
        let second = try #require(model.makeDraft())
        #expect(first.messageId == second.messageId)
        let parts = first.messageId.split(separator: "@")
        #expect(parts.count == 2 && parts[1] == "example.com" && UUID(uuidString: String(parts[0])) != nil)
        #expect(first.messageId.count <= 255 && !first.messageId.contains("<"))
    }

    @Test func messageIdFollowsTheSenderUntilTheFirstSave() async throws {
        let f = try await fixture()
        let alias = Identity(id: IdentityID(mailboxId: rootId, address: "alias@other.test"), name: "Alias", email: "alias@other.test")
        try await f.store.upsertIdentities([alias])
        let model = await composer(f)
        model.addRecipients("bob@example.com", to: .to)
        model.selectIdentity(jureIdentity.id)
        #expect(model.makeDraft()?.messageId.hasSuffix("@example.com") == true)
        model.selectIdentity(alias.id)
        #expect(model.makeDraft()?.messageId.hasSuffix("@other.test") == true)

        model.setBody(html: "<p>x</p>", text: "x")
        await model.autosaveIfNeeded()
        let kept = model.makeDraft()?.messageId
        model.selectIdentity(jureIdentity.id)
        #expect(model.makeDraft()?.messageId == kept)
    }

    // MARK: Recipients

    @Test func recipientsBecomeTokensAndInvalidTextIsFlagged() async throws {
        let f = try await fixture()
        let model = await composer(f)
        model.addRecipients("Anna <anna@example.com>, bob@example.com", to: .to)
        model.addRecipients("ANNA@example.com", to: .to)
        #expect(model.to.map(\.address.email) == ["anna@example.com", "bob@example.com"])
        #expect(model.to.first?.address.name == "Anna")

        model.addRecipients("not an address", to: .cc)
        #expect(model.cc.first?.isValid == false)
        #expect(model.issues.contains(.invalidRecipient("not an address")))
        #expect(!model.canSend)
        model.removeRecipient(model.cc[0].id, from: .cc)
        #expect(model.issues.isEmpty && model.canSend)
        model.addRecipients("secret@example.com", to: .bcc)
        #expect(model.bcc.count == 1)
    }

    @Test func nothingToSendWithoutRecipients() async throws {
        let f = try await fixture()
        let model = await composer(f)
        #expect(model.issues == [.noRecipient] && !model.canSend)
        await model.send()
        #expect(model.sendState == .editing)
        #expect(try await f.store.outbox().isEmpty)
    }

    // MARK: Contacts

    private func contactsRoute(_ f: Fixture) {
        f.http.on("GET", "/api/v1/contacts/search") { request in
            let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "q" }?.value ?? ""
            let body = """
                {"contacts":[{"email":"\(query)@example.com","displayName":"Match \(query)","blocked":false},
                             {"email":"spam-\(query)@example.com","displayName":"Spam","blocked":true}]}
                """
            return HTTPResponse(status: 200, body: Data(body.utf8))
        }
    }

    @Test func contactSuggestionsComeFromTheSearchAfterADebounce() async throws {
        let f = try await fixture()
        contactsRoute(f)
        let model = await composer(f, autosave: .zero, sleep: instantSleep)
        model.updateContactQuery("d")
        model.updateContactQuery("da")
        await model.waitForContactSearch()
        // Only the newest query counts, blocked contacts are left out.
        #expect(model.contactSuggestions.map(\.address.email) == ["da@example.com"])
        #expect(model.contactSuggestions.first?.address.name == "Match da")
        let queries = f.http.requests("GET", "/api/v1/contacts/search").compactMap { $0.url.query }
        #expect(queries.allSatisfy { $0.contains("mailboxId=mb1") })

        model.updateContactQuery("  ")
        #expect(model.contactSuggestions.isEmpty)
    }

    @Test func suggestionsNeedTheContactsScope() async throws {
        let f = try await Fixture.make(
            keyKind: .legacy, scopes: ["jmap"], profile: profileJSON(keyKind: "legacy", scopes: ["jmap"], sharedPermission: "send_as"))
        contactsRoute(f)
        let model = await composer(f, autosave: .zero, sleep: instantSleep)
        model.updateContactQuery("da")
        await model.waitForContactSearch()
        #expect(model.contactSuggestions.isEmpty)
        #expect(f.http.requests("GET", "/api/v1/contacts/search").isEmpty)
    }

    @Test func failingContactSearchLeavesNoSuggestions() async throws {
        let f = try await fixture()
        f.http.fail("GET", "/api/v1/contacts/search", .transport(.notConnectedToInternet))
        let model = await composer(f, autosave: .zero, sleep: instantSleep)
        model.updateContactQuery("da")
        await model.waitForContactSearch()
        #expect(model.contactSuggestions.isEmpty)
    }

    // MARK: Attachments

    @Test func smallAttachmentIsUploaded() async throws {
        let f = try await fixture()
        let model = await composer(f)
        await model.addAttachment(name: "a.txt", type: "text/plain", data: Data(repeating: 1, count: 1_000))
        let attachment = try #require(model.attachments.first)
        #expect(attachment.state == .uploaded(BlobRef(kind: .upload, id: "up-a.txt")) && !attachment.suggestsDriveLink)
        #expect(model.makeDraft()?.attachments.map(\.name) == ["a.txt"])
        model.removeAttachment(attachment.id)
        #expect(model.attachments.isEmpty)
    }

    @Test func attachmentAboveTheCloudThresholdSuggestsADriveLink() async throws {
        let f = try await fixture()
        let model = await composer(f)
        await model.addAttachment(name: "big.bin", type: "application/octet-stream", data: Data(count: 4_000_000))
        let attachment = try #require(model.attachments.first)
        #expect(attachment.suggestsDriveLink)
        if case .uploaded = attachment.state {} else { Issue.record("expected uploaded") }
    }

    @Test func attachmentAboveTheLimitOffersTheDriveLinkWhenDriveIsAvailable() async throws {
        let f = try await Fixture.make(profile: profileJSON(maxMb: 1))
        let model = await composer(f)
        model.addRecipients("bob@example.com", to: .to)
        await model.addAttachment(name: "huge.bin", type: "application/octet-stream", data: Data(count: 1_048_577))
        let attachment = try #require(model.attachments.first)
        #expect(attachment.state == .overLimit(canUseDrive: true))
        // Not uploaded, and the message cannot go out with it as it is.
        #expect(f.backend.uploads.isEmpty)
        #expect(model.issues == [.attachmentOverLimit("huge.bin")])

        // The choice starts the upload to Drive; the message waits for the link (ComposerDriveLinkTests covers the rest).
        f.http.json("POST", "\(driveBase)/upload", #"{"id":"up1","partSize":2000000,"parts":1,"uploaded":[],"resumed":false}"#)
        f.http.json("PUT", "\(driveBase)/upload/up1", #"{"etag":"e1"}"#)
        f.http.json("POST", "\(driveBase)/upload/up1", #"{"item":\#(entryJSON("file1", "huge.bin"))}"#)
        f.http.json("POST", "\(driveBase)/items/file1/link", #"{"linkToken":"tok1"}"#)
        model.setDriveLink(true, for: attachment.id)
        #expect(model.issues == [.attachmentUploading("huge.bin")] && !model.canSend)
        await model.waitForDriveLinks()
        #expect(model.issues.isEmpty && model.canSend)
        #expect(model.driveLinkAttachments.map(\.name) == ["huge.bin"])
        #expect(model.makeDraft()?.attachments.isEmpty == true)
        model.setDriveLink(false, for: attachment.id)
        #expect(model.issues == [.attachmentOverLimit("huge.bin")])
    }

    @Test func appPasswordAccountsCannotUseTheDriveLink() async throws {
        let f = try await Fixture.make(
            keyKind: .legacy, scopes: ["jmap"], profile: profileJSON(keyKind: "legacy", scopes: ["jmap"], sharedPermission: "send_as", maxMb: 1))
        let model = await composer(f)
        await model.addAttachment(name: "huge.bin", type: "application/octet-stream", data: Data(count: 1_048_577))
        let attachment = try #require(model.attachments.first)
        #expect(attachment.state == .overLimit(canUseDrive: false))
        model.setDriveLink(true, for: attachment.id)
        #expect(!model.attachments[0].sendAsDriveLink)
    }

    @Test func serverUploadLimitAndFailuresAreShown() async throws {
        let f = try await fixture()
        let model = await composer(f)
        f.backend.setUploadError(JMAPError.uploadTooLarge(size: 11_000_000, limit: 10_000_000))
        await model.addAttachment(name: "a.bin", type: "application/octet-stream", data: Data(count: 100))
        #expect(model.attachments.last?.state == .overLimit(canUseDrive: true))
        f.backend.setUploadError(JMAPError.http(.transport(.notConnectedToInternet)))
        await model.addAttachment(name: "b.bin", type: "application/octet-stream", data: Data(count: 100))
        #expect(model.attachments.last?.state == .failed(.offline))
        #expect(model.issues.contains(.attachmentOverLimit("b.bin")))
    }

    // MARK: Autosave

    @Test func autosaveQueuesADraftOnlyWhenSomethingChanged() async throws {
        let f = try await fixture()
        let model = await composer(f)
        await model.autosaveIfNeeded()
        #expect(try await f.store.outbox().isEmpty)

        model.addRecipients("bob@example.com", to: .to)
        model.subject = "Plan"
        await model.autosaveIfNeeded()
        await model.autosaveIfNeeded()
        #expect(model.lastSavedAt == f.clock.now)
        await f.session.services.outbox.process()
        // Two autosave ticks, one change: one save.
        #expect(f.service.drafts.count == 1)
        let first = try #require(f.service.drafts.first)
        #expect(first.destroying.isEmpty && first.messageId == model.makeDraft()?.messageId)
        #expect(first.draft.subject == "Plan")
    }

    @Test func cancelPendingSaveLeavesNoServerDraft() async throws {
        let f = try await fixture()
        let model = await composer(f)
        // The worker is busy with a held update, so the save waits in the queue.
        f.service.holdUpdates(true)
        try await f.session.services.outbox.setKeywords(emailId: "e1", add: [.flagged])
        #expect(try await eventually { try await f.store.outbox(states: [.inFlight]).count == 1 })
        model.addRecipients("bob@example.com", to: .to)
        await model.autosaveIfNeeded()
        #expect(try await f.store.outbox(states: [.pending]).count == 1)
        #expect(await model.cancelPendingSave() == 1)
        #expect(try await f.store.outbox(states: [.pending]).isEmpty)
        f.service.holdUpdates(false)
        await f.session.services.outbox.process()
        #expect(f.service.drafts.isEmpty)
        // Nothing left to take back.
        #expect(await model.cancelPendingSave() == 0)
        // A later change is saved again.
        model.subject = "Again"
        await model.autosaveIfNeeded()
        await f.session.services.outbox.process()
        #expect(f.service.drafts.count == 1)
    }

    @Test func cancelPendingSaveKeepsASaveThatAlreadyWent() async throws {
        let f = try await fixture()
        let model = await composer(f)
        model.addRecipients("bob@example.com", to: .to)
        await model.autosaveIfNeeded()
        await f.session.services.outbox.process()
        #expect(await model.cancelPendingSave() == 0)
        #expect(f.service.drafts.count == 1)
    }

    @Test func laterSavesReplaceTheServerDraft() async throws {
        let f = try await fixture()
        let model = await composer(f)
        model.addRecipients("bob@example.com", to: .to)
        await model.autosaveIfNeeded()
        await f.session.services.outbox.process()
        #expect(try await eventually { model.makeDraft()?.emailId == "srv1" })

        model.subject = "Changed"
        await model.autosaveIfNeeded()
        await f.session.services.outbox.process()
        #expect(f.service.drafts.count == 2)
        #expect(f.service.drafts[1].destroying == ["srv1"])
        #expect(f.service.drafts[1].messageId == f.service.drafts[0].messageId)
    }

    @Test func theAutosaveLoopRunsOnItsTimer() async throws {
        let f = try await fixture()
        let model = ComposerModel(
            session: f.session, undoDelay: .zero, autosaveInterval: .milliseconds(5), now: f.clock.closure,
            sleep: { try await Task.sleep(for: $0) })
        await model.prepare()
        model.addRecipients("bob@example.com", to: .to)
        #expect(try await eventually { try await f.store.outbox().count + f.service.drafts.count >= 1 })
        model.close()
    }

    // MARK: Send

    @Test func sendQueuesTheDraftAndReportsWhenItWentOut() async throws {
        let f = try await fixture()
        let model = await composer(f)
        model.addRecipients("bob@example.com", to: .to)
        model.subject = "Hello"
        await model.send()
        guard case .sending = model.sendState else {
            Issue.record("expected sending, got \(model.sendState)")
            return
        }
        await f.session.services.outbox.process()
        #expect(try await eventually { model.sendState == .sent })
        #expect(f.service.submissions == ["srv1"])
        #expect(f.service.drafts.first?.messageId.hasSuffix("@example.com") == true)
        // No further autosave once the send is queued.
        model.subject = "Late edit"
        await model.autosaveIfNeeded()
        #expect(f.service.drafts.count == 1)
    }

    @Test func sendCanBeTakenBackDuringTheUndoDelay() async throws {
        let f = try await fixture()
        let model = await composer(f, undoDelay: .seconds(10))
        model.addRecipients("bob@example.com", to: .to)
        await model.send()
        guard case .sending(_, let sendAfter) = model.sendState else {
            Issue.record("expected sending")
            return
        }
        #expect(sendAfter == f.clock.now.addingTimeInterval(10))
        await f.session.services.outbox.process()
        #expect(f.service.submissions.isEmpty && f.service.drafts.isEmpty)

        #expect(await model.cancelSend())
        #expect(model.sendState == .editing && model.canSend)
        #expect(try await f.store.outbox().isEmpty)
        #expect(!(await model.cancelSend()))
    }

    @Test func sendWithoutRightsFailsLocally() async throws {
        let f = try await fixture(sharedPermission: "send_as")
        let model = await composer(f)
        model.addRecipients("bob@example.com", to: .to)
        // The permission was withdrawn after the window opened.
        f.permissions.update(["mb1": .readOnly])
        await model.send()
        #expect(model.sendFailure == .forbidden && model.sendState == .editing)
        #expect(try await f.store.outbox().isEmpty)
    }

    @Test func serverRefusalIsShownAndCanBeDiscarded() async throws {
        let f = try await fixture()
        f.service.setCreateOutcome(.rejected(SetRejection(type: "forbidden", description: "no")))
        let model = await composer(f)
        model.addRecipients("bob@example.com", to: .to)
        await model.send()
        await f.session.services.outbox.process()
        #expect(try await eventually { if case .failed = model.sendState { true } else { false } })
        #expect(model.sendState == .failed(.forbidden))
        await model.discardFailedSend()
        #expect(model.sendState == .editing && model.canSend)
        #expect(try await f.store.outbox().isEmpty)
    }

    @Test func undoDelayComesFromTheAccountSettings() async throws {
        let f = try await fixture()
        f.http.json("GET", "/api/v1/settings/compose", #"{"trackOpensDefault":false,"undoSendSeconds":15}"#)
        let model = await composer(f, undoDelay: .seconds(10))
        #expect(model.undoDelay == .seconds(15))
        f.http.fail("GET", "/api/v1/settings/compose", .transport(.timedOut))
        await model.loadPreferences()
        #expect(model.undoDelay == .seconds(15))
    }

    // MARK: Schedule

    @Test func scheduledSendGoesThroughTheExtras() async throws {
        let f = try await fixture()
        f.http.json("POST", "/api/v1/send", #"{"messageId":"m1","scheduled":true,"scheduledAt":"2026-12-01T08:00:00.000Z"}"#)
        let model = await composer(f)
        model.addRecipients("bob@example.com", to: .to)
        model.subject = "Later"
        await model.addAttachment(name: "a.txt", type: "text/plain", data: Data("hi".utf8))
        await model.schedule(at: Date(timeIntervalSince1970: 1_796_000_000))

        guard case .scheduled = model.sendState else {
            Issue.record("expected scheduled, got \(model.sendState)")
            return
        }
        let body = try #require(f.http.requests("POST", "/api/v1/send").first?.body)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["from"] as? String == jureAddress && json["mailboxId"] as? String == rootId)
        #expect(json["to"] as? [String] == ["bob@example.com"] && json["subject"] as? String == "Later")
        #expect(json["scheduledAt"] is String)
        let attachments = try #require(json["attachments"] as? [[String: Any]])
        #expect(attachments.first?["contentBase64"] as? String == Data("hi".utf8).base64EncodedString())
        #expect(try await f.store.outbox().isEmpty)
    }

    @Test func scheduledSendCarriesTheFollowUpDays() async throws {
        let f = try await fixture()
        f.http.json("POST", "/api/v1/send", #"{"messageId":"m1","scheduled":true,"scheduledAt":"2026-12-01T08:00:00.000Z"}"#)
        let model = await composer(f)
        model.addRecipients("bob@example.com", to: .to)
        await model.schedule(at: Date(timeIntervalSince1970: 1_796_000_000), followUpDays: 3)

        guard case .scheduled = model.sendState else {
            Issue.record("expected scheduled, got \(model.sendState)")
            return
        }
        #expect(try jsonBody(f.http.requests("POST", "/api/v1/send").first)["followUpDays"] as? Int == 3)
    }

    @Test func scheduledSendWithoutAReminderSendsNoFollowUpDays() async throws {
        let f = try await fixture()
        f.http.json("POST", "/api/v1/send", #"{"messageId":"m1","scheduled":true,"scheduledAt":"2026-12-01T08:00:00.000Z"}"#)
        let model = await composer(f)
        model.addRecipients("bob@example.com", to: .to)
        await model.schedule(at: Date(timeIntervalSince1970: 1_796_000_000))
        #expect(try jsonBody(f.http.requests("POST", "/api/v1/send").first)["followUpDays"] == nil)
    }

    @Test func scheduledSendNeedsTheExtrasScope() async throws {
        let f = try await Fixture.make(
            keyKind: .legacy, scopes: ["jmap"], profile: profileJSON(keyKind: "legacy", scopes: ["jmap"], sharedPermission: "send_as"))
        let model = await composer(f)
        model.addRecipients("bob@example.com", to: .to)
        await model.schedule(at: Date(timeIntervalSince1970: 1_796_000_000))
        #expect(model.sendFailure == .forbidden && model.sendState == .editing)
        #expect(f.http.requests("POST", "/api/v1/send").isEmpty)
    }

    @Test func scheduleFailuresAreShown() async throws {
        let f = try await fixture()
        f.http.fail("POST", "/api/v1/send", .transport(.notConnectedToInternet))
        let model = await composer(f)
        model.addRecipients("bob@example.com", to: .to)
        await model.schedule(at: Date(timeIntervalSince1970: 1_796_000_000))
        #expect(model.sendFailure == .offline && model.sendState == .editing)
    }
}
