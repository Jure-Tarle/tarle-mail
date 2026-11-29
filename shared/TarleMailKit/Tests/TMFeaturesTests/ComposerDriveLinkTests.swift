import Foundation
import Testing
import TMJMAP
import TMModel
import TMNetworking
import TMServerAPI
@testable import TMFeatures

/// Attachments over the limit that go as Drive links (plans/01 M5.2, M8.4, plans/02 I5.2, I8.4): the file is uploaded to
/// Drive, its public link is created only when the message is sent or scheduled and goes into both bodies of the message,
/// nothing is sent without it, and a file that never goes out is deleted from Drive again.
@MainActor
struct ComposerDriveLinkTests {
    private let start = "\(driveBase)/upload"
    private let part = "\(driveBase)/upload/up1"
    private let link = "\(driveBase)/items/file1/link"
    private let item = "\(driveBase)/items/file1"
    private let linkURL = "https://mail.example.test/d/tok1"
    private let sendRoute = "/api/v1/send"
    private let huge = Data(count: 1_048_577)

    private func fixture(maxMb: Int = 1, scopes: [String] = ["jmap", "mail:extras", "settings", "contacts", "drive"]) async throws -> Fixture {
        let f = try await Fixture.make(profile: profileJSON(scopes: scopes, maxMb: maxMb))
        f.http.json("POST", start, #"{"id":"up1","partSize":2000000,"parts":1,"uploaded":[],"resumed":false}"#)
        f.http.json("PUT", part, #"{"etag":"e1"}"#)
        f.http.json("POST", part, #"{"item":\#(entryJSON("file1", "huge.bin", size: 1_048_577))}"#)
        f.http.json("POST", link, #"{"linkToken":"tok1"}"#)
        f.http.json("PATCH", item, #"{"item":\#(entryJSON("file1", "huge.bin", size: 1_048_577))}"#)
        f.http.json("DELETE", item, "{}")
        return f
    }

    private func composer(_ f: Fixture, undoDelay: Duration = .zero) async -> ComposerModel {
        let model = ComposerModel(
            session: f.session, undoDelay: undoDelay, autosaveInterval: .seconds(5), now: f.clock.closure, sleep: neverSleep,
            dateText: { _ in "DATE" })
        await model.prepare()
        model.addRecipients("bob@example.com", to: .to)
        return model
    }

    /// A composer with the over-limit attachment added and sent as a Drive link.
    private func chosen(_ f: Fixture) async throws -> (model: ComposerModel, id: UUID) {
        let model = await composer(f)
        await model.addAttachment(name: "huge.bin", type: "application/octet-stream", data: huge)
        let id = try #require(model.attachments.first?.id)
        model.setDriveLink(true, for: id)
        return (model, id)
    }

    // MARK: Upload and link

    @Test func choosingTheLinkUploadsTheFileAndCreatesNoLink() async throws {
        let f = try await fixture()
        let (model, _) = try await chosen(f)
        #expect(model.attachments[0].driveLink == .uploading(0))
        await model.waitForDriveLinks()

        #expect(model.attachments[0].driveLink == .uploaded)
        let started = try jsonBody(try #require(f.http.requests("POST", start).first))
        #expect(started["name"] as? String == "huge.bin" && started["size"] as? Int == 1_048_577)
        #expect(started["parentId"] == nil || started["parentId"] is NSNull)
        #expect(f.http.requests("PUT", part).count == 1)
        // The file is in Drive and private: no link exists before the send.
        #expect(f.http.requests("POST", link).isEmpty)
        #expect(f.backend.uploads.isEmpty)
        // The file left the device's temporary folder once it is in Drive.
        let directory = FileManager.default.temporaryDirectory.appending(path: "tarle-mail-compose-\(model.draftID.uuidString)")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).isEmpty)
        model.close()
    }

    @Test func theLinkGoesIntoBothBodiesOfTheSentMessageAndNoAttachmentBlobIsSent() async throws {
        let f = try await fixture()
        let (model, _) = try await chosen(f)
        model.setBody(html: "<p>Hello</p>", text: "Hello")
        await model.waitForDriveLinks()
        await model.send()
        await f.session.services.outbox.process()

        let draft = try #require(f.service.drafts.first?.draft)
        #expect(draft.attachments.isEmpty)
        let html = try #require(draft.htmlBody)
        #expect(html.hasPrefix("<p>Hello</p>"))
        #expect(html.contains("<p>Files shared through Tarle Mail:</p>"))
        #expect(html.contains(#"<li>huge.bin (1.0 MB): <a href="\#(linkURL)">Download file</a></li>"#))
        #expect(draft.textBody == "Hello\n\nFiles shared through Tarle Mail:\n\nhuge.bin (1.0 MB): \(linkURL)")
        // The editor's own content is untouched.
        #expect(model.htmlBody == "<p>Hello</p>" && model.textBody == "Hello")
    }

    @Test func theLinkIsCreatedWhenTheMessageIsSentNotBefore() async throws {
        let f = try await fixture()
        let (model, _) = try await chosen(f)
        model.setBody(html: "<p>Hello</p>", text: "Hello")
        await model.waitForDriveLinks()
        #expect(f.http.requests("POST", link).isEmpty)
        // What the composer holds before the send has no link, also as a draft.
        let draft = try #require(model.makeDraft())
        #expect(draft.attachments.isEmpty && draft.textBody == "Hello" && draft.htmlBody == "<p>Hello</p>")

        await model.send()
        #expect(model.attachments[0].driveLink == .ready(URL(string: linkURL)!))
        #expect(try jsonBody(try #require(f.http.requests("POST", link).first))["enabled"] as? Bool == true)
        #expect(f.http.requests("POST", link).count == 1)
    }

    @Test func sendSubmitsTheLinkAndNotTheFile() async throws {
        let f = try await fixture()
        let (model, _) = try await chosen(f)
        model.setBody(html: "<p>Hello</p>", text: "Hello")
        await model.waitForDriveLinks()
        await model.send()
        guard case .sending = model.sendState else {
            Issue.record("expected sending, got \(model.sendState), failure \(String(describing: model.sendFailure))")
            return
        }
        await f.session.services.outbox.process()
        #expect(try await eventually { model.sendState == .sent })
        let saved = try #require(f.service.drafts.first?.draft)
        #expect(saved.attachments.isEmpty)
        #expect(saved.htmlBody?.contains(linkURL) == true && saved.textBody?.contains(linkURL) == true)
        #expect(saved.textBody?.contains("huge.bin (1.0 MB)") == true)
        #expect(f.service.submissions == ["srv1"])
    }

    @Test func plainTextMessagesGetTheLinkInTheTextOnly() async throws {
        let f = try await fixture()
        let (model, _) = try await chosen(f)
        model.setBody(html: "", text: "Hello")
        await model.waitForDriveLinks()
        await model.send()
        await f.session.services.outbox.process()
        let draft = try #require(f.service.drafts.first?.draft)
        #expect(draft.htmlBody == nil && draft.textBody?.contains(linkURL) == true)
    }

    @Test func fileNamesAreEscapedInTheHTMLBlock() {
        let block = DriveLinkBlock(entries: [.init(name: "a<b>&\"c\".bin", size: 12_345_678, url: URL(string: "https://x.test/d/t?a=1&b=2")!)])
        let html = block.appendingHTML(to: "")
        #expect(html.contains("a&lt;b&gt;&amp;&quot;c&quot;.bin (12.3 MB)"))
        #expect(html.contains(#"href="https://x.test/d/t?a=1&amp;b=2""#) && !html.contains("<b>"))
        #expect(DriveLinkBlock(entries: []).appendingHTML(to: "<p>x</p>") == "<p>x</p>")
        #expect(DriveLinkBlock(entries: []).appendingText(to: "x") == "x")
        #expect(block.appendingText(to: "").hasPrefix("Files shared through Tarle Mail:\n\n"))
    }

    // MARK: Blocking

    @Test func aFailedUploadBlocksTheSendAndTheFileIsNeverLeftOut() async throws {
        let f = try await fixture()
        f.http.fail("POST", start, .transport(.notConnectedToInternet))
        let (model, _) = try await chosen(f)
        await model.waitForDriveLinks()
        #expect(model.attachments[0].driveLink == .failed(.offline))
        #expect(model.makeDraft()?.attachments.isEmpty == true)

        await model.send()
        #expect(model.sendState == .editing && model.sendFailure == .offline)
        await f.session.services.outbox.process()
        #expect(f.service.submissions.isEmpty && f.service.drafts.isEmpty)
        #expect(try await f.store.outbox().isEmpty)
        #expect(!model.isPreparingDriveLinks)
    }

    @Test func sendingAgainRepeatsTheFailedUpload() async throws {
        let f = try await fixture()
        f.http.fail("POST", start, .transport(.notConnectedToInternet))
        let (model, id) = try await chosen(f)
        await model.waitForDriveLinks()
        await model.send()
        #expect(model.sendState == .editing)

        f.http.json("POST", start, #"{"id":"up1","partSize":2000000,"parts":1,"uploaded":[],"resumed":false}"#)
        await model.send()
        guard case .sending = model.sendState else {
            Issue.record("expected sending, got \(model.sendState)")
            return
        }
        #expect(model.attachments.first { $0.id == id }?.driveLink == .ready(URL(string: linkURL)!))
        await f.session.services.outbox.process()
        #expect(f.service.drafts.first?.draft.attachments.isEmpty == true)
        #expect(f.service.drafts.first?.draft.textBody?.contains(linkURL) == true)
    }

    @Test func retryDriveLinkRepeatsAFailedUpload() async throws {
        let f = try await fixture()
        f.http.fail("POST", start, .transport(.notConnectedToInternet))
        let (model, id) = try await chosen(f)
        await model.waitForDriveLinks()
        f.http.json("POST", start, #"{"id":"up1","partSize":2000000,"parts":1,"uploaded":[],"resumed":false}"#)
        model.retryDriveLink(for: id)
        await model.waitForDriveLinks()
        #expect(model.attachments[0].driveLink == .uploaded)
    }

    @Test func aLinkTheServerDoesNotCreateIsAFailureThatNamesTheFile() async throws {
        let f = try await fixture()
        f.http.json("POST", link, #"{"linkToken":null}"#)
        let (model, _) = try await chosen(f)
        await model.waitForDriveLinks()
        await model.send()
        #expect(model.sendState == .editing)
        guard case .failed(let message) = model.sendFailure else {
            Issue.record("expected a failure with a message, got \(String(describing: model.sendFailure))")
            return
        }
        #expect(message.contains("huge.bin"))
        #expect(try await f.store.outbox().isEmpty)
        // The file stays in Drive, private, for the next try.
        #expect(model.attachments[0].driveLink == .uploaded)
    }

    @Test func theSendWaitsWhileTheLinkIsStillUploading() async throws {
        let f = try await fixture()
        let (model, _) = try await chosen(f)
        // Right after the choice the upload runs: the message is not ready and the issue says why.
        #expect(model.attachments[0].driveLink == .uploading(0))
        #expect(model.issues == [.attachmentUploading("huge.bin")] && !model.canSend)
        await model.waitForDriveLinks()
        #expect(model.issues.isEmpty && model.canSend)
    }

    @Test func takingTheChoiceBackStopsTheUploadAndLeavesNothingInTheMessage() async throws {
        let f = try await fixture()
        let (model, id) = try await chosen(f)
        model.setDriveLink(false, for: id)
        await model.waitForDriveLinks()
        #expect(model.attachments[0].driveLink == .none && !model.attachments[0].sendAsDriveLink)
        let draft = try #require(model.makeDraft())
        #expect(!draft.textBody.contains(linkURL) && draft.attachments.isEmpty)
        #expect(model.issues == [.attachmentOverLimit("huge.bin")])
        // Whatever the stopped upload put into Drive is deleted again.
        await model.waitForDriveCleanup()
        #expect(f.http.requests("POST", link).allSatisfy { (try? jsonBody($0))?["enabled"] as? Bool == false })
        #expect(f.http.requests("DELETE", item).count <= 1)
    }

    @Test func aRemovedAttachmentLeavesNoLinkAndNoFileInDrive() async throws {
        let f = try await fixture()
        let (model, id) = try await chosen(f)
        await model.waitForDriveLinks()
        model.removeAttachment(id)
        await model.waitForDriveCleanup()
        let draft = try #require(model.makeDraft())
        #expect(!draft.textBody.contains(linkURL))
        #expect(f.http.requests("PATCH", item).count == 1 && f.http.requests("DELETE", item).count == 1)
        #expect(f.http.requests("POST", link).allSatisfy { (try? jsonBody($0))?["enabled"] as? Bool == false })
    }

    @Test func takingTheChoiceBackAfterTheUploadDeletesTheFileFromDrive() async throws {
        let f = try await fixture()
        let (model, id) = try await chosen(f)
        await model.waitForDriveLinks()
        model.setDriveLink(false, for: id)
        await model.waitForDriveCleanup()
        #expect(model.attachments[0].driveLink == .none)
        #expect(f.http.requests("PATCH", item).count == 1 && f.http.requests("DELETE", item).count == 1)
        #expect(f.http.requests("POST", link).allSatisfy { (try? jsonBody($0))?["enabled"] as? Bool == false })
    }

    @Test func closingTheComposerWithoutSendingDeletesTheUploadedFile() async throws {
        let f = try await fixture()
        let (model, _) = try await chosen(f)
        await model.waitForDriveLinks()
        model.close()
        await model.waitForDriveCleanup()
        #expect(f.http.requests("PATCH", item).count == 1 && f.http.requests("DELETE", item).count == 1)
        #expect(f.http.requests("POST", link).allSatisfy { (try? jsonBody($0))?["enabled"] as? Bool == false })
    }

    @Test func closingAfterTheSendKeepsTheFileAndItsLink() async throws {
        let f = try await fixture()
        let (model, _) = try await chosen(f)
        await model.waitForDriveLinks()
        await model.send()
        await f.session.services.outbox.process()
        #expect(try await eventually { model.sendState == .sent })
        model.close()
        await model.waitForDriveCleanup()
        #expect(f.http.requests("DELETE", item).isEmpty && f.http.requests("PATCH", item).isEmpty)
        #expect(f.http.requests("POST", link).count == 1)
    }

    @Test func takingTheSendBackSwitchesTheLinkOffUntilTheNextSend() async throws {
        let f = try await fixture()
        let (model, _) = try await chosen(f)
        await model.waitForDriveLinks()
        // A long undo delay keeps the message in the outbox.
        model.undoDelay = .seconds(60)
        await model.send()
        #expect(model.attachments[0].driveLink == .ready(URL(string: linkURL)!))
        #expect(await model.cancelSend())
        #expect(model.attachments[0].driveLink == .uploaded)
        let calls = f.http.requests("POST", link).compactMap { try? jsonBody($0)["enabled"] as? Bool }
        #expect(calls == [true, false])
        // Back in the composer: neither the saved draft nor discarding it leaves the link public.
        #expect(model.makeDraft()?.textBody.contains(linkURL) == false)
        model.close()
        await model.waitForDriveCleanup()
        #expect(f.http.requests("DELETE", item).count == 1)
    }

    @Test func theServerUploadLimitAlsoOffersTheLink() async throws {
        let f = try await fixture(maxMb: 25)
        f.backend.setUploadError(JMAPError.uploadTooLarge(size: 11_000_000, limit: 10_000_000))
        let model = await composer(f)
        await model.addAttachment(name: "huge.bin", type: "application/octet-stream", data: Data(count: 500))
        let id = try #require(model.attachments.first?.id)
        #expect(model.attachments[0].state == .overLimit(canUseDrive: true))
        model.setDriveLink(true, for: id)
        await model.waitForDriveLinks()
        #expect(model.attachments[0].driveLink == .uploaded)
    }

    // MARK: Autosave and schedule

    @Test func autosaveNeverStoresALinkBeforeTheSend() async throws {
        let f = try await fixture()
        let (model, _) = try await chosen(f)
        model.setBody(html: "<p>Hello</p>", text: "Hello")
        await model.waitForDriveLinks()
        await model.autosaveIfNeeded()
        await f.session.services.outbox.process()
        let saved = try #require(f.service.drafts.first?.draft)
        #expect(saved.attachments.isEmpty && saved.textBody == "Hello" && saved.htmlBody == "<p>Hello</p>")
        #expect(f.http.requests("POST", link).isEmpty)
    }

    @Test func scheduledSendCarriesTheLinkAndNoFile() async throws {
        let f = try await fixture()
        f.http.json("POST", sendRoute, #"{"messageId":"m1","scheduled":true,"scheduledAt":"2026-12-01T08:00:00.000Z"}"#)
        let (model, _) = try await chosen(f)
        model.setBody(html: "<p>Hello</p>", text: "Hello")
        await model.waitForDriveLinks()
        await model.schedule(at: Date(timeIntervalSince1970: 1_796_000_000))
        guard case .scheduled = model.sendState else {
            Issue.record("expected scheduled, got \(model.sendState), failure \(String(describing: model.sendFailure))")
            return
        }
        let json = try jsonBody(try #require(f.http.requests("POST", sendRoute).first))
        #expect(json["attachments"] == nil || json["attachments"] is NSNull)
        #expect((json["html"] as? String)?.contains(#"<a href="\#(linkURL)">Download file</a>"#) == true)
        #expect((json["text"] as? String) == "Hello\n\nFiles shared through Tarle Mail:\n\nhuge.bin (1.0 MB): \(linkURL)")
    }

    @Test func aFailedUploadBlocksTheScheduleToo() async throws {
        let f = try await fixture()
        f.http.fail("POST", start, .transport(.notConnectedToInternet))
        let (model, _) = try await chosen(f)
        await model.waitForDriveLinks()
        await model.schedule(at: Date(timeIntervalSince1970: 1_796_000_000))
        #expect(model.sendState == .editing && model.sendFailure == .offline)
        #expect(f.http.requests("POST", sendRoute).isEmpty)
    }
}
