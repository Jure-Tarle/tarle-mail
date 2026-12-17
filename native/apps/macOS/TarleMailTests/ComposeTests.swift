import AppKit
import Foundation
import SwiftUI
import Testing
import TMFeatures
import TMMailContent
import TMModel
@testable import TarleMail

/// The composer on top of the fake server: what the window builds for a request, and the rich text bridge (plans/01 M5).
@MainActor
@Suite("Composer")
struct ComposeTests {
    private func snapshots() -> ComposeSnapshotStore {
        ComposeSnapshotStore(directory: FileManager.default.temporaryDirectory.appending(path: "tm-snapshots-\(UUID().uuidString)"))
    }

    private func model(_ request: ComposeRequest, session: AccountSession, store: ComposeSnapshotStore? = nil) async throws -> ComposerModel {
        try await ComposerFactory.model(for: request, session: session, snapshots: store ?? snapshots())
    }

    @Test func replyAddressesTheSenderQuotesTheMessageAndKeepsTheSubjectPrefixOnce() async throws {
        let (_, session) = try await signedInApp()
        let composer = try await model(.answering(.reply, emailID: "m4", accountID: session.id.rawValue), session: session)
        #expect(composer.to.map(\.address.email) == ["grace@example.test"])
        #expect(composer.cc.isEmpty)
        #expect(composer.subject == "Re: Project plan")
        #expect(composer.selectedIdentity?.email == "ada@example.test")
        #expect(composer.htmlBody.contains("<blockquote"))
        #expect(composer.htmlBody.contains("data-tm-signature"))
        #expect(composer.textBody.contains("> Hello Ada,"))
        #expect(composer.attachments.isEmpty)
    }

    @Test func forwardKeepsTheAttachmentsAndStartsWithoutRecipients() async throws {
        let (_, session) = try await signedInApp()
        let composer = try await model(.answering(.forward, emailID: "m3", accountID: session.id.rawValue), session: session)
        #expect(composer.subject == "Fwd: Invoice 2026-11")
        #expect(composer.to.isEmpty)
        #expect(composer.attachments.map(\.name) == ["invoice-2026-11.pdf"])
        // The marker is localized: the test host follows the language of the Mac.
        #expect(composer.htmlBody.contains(String(localized: "---------- Forwarded message ----------")))
    }

    @Test func mailtoLinkFillsTheFields() async throws {
        let (_, session) = try await signedInApp()
        let link = try #require(URL(string: "mailto:grace@example.test?subject=Lunch%3F&body=Noon%3F"))
        guard case .compose(let components) = LinkPolicy(allowsCalls: false).decide(url: link) else {
            Issue.record("The link should open the composer")
            return
        }
        let request = ComposeRequest.mailto(components, accountID: session.id.rawValue)
        let composer = try await model(request, session: session)
        #expect(composer.to.map(\.address.email) == ["grace@example.test"])
        #expect(composer.subject == "Lunch?")
        #expect(composer.textBody.hasPrefix("Noon?"))
    }

    @Test func quickReplyTextGoesAboveTheQuote() async throws {
        let (_, session) = try await signedInApp()
        let request = ComposeRequest.answering(.reply, emailID: "m4", accountID: session.id.rawValue, seedText: "Thanks, paid.\nAda")
        let composer = try await model(request, session: session)
        #expect(composer.htmlBody.hasPrefix("<div>Thanks, paid.</div><div>Ada</div>"))
        #expect(composer.textBody.hasPrefix("Thanks, paid.\nAda"))
        #expect(composer.htmlBody.contains("<blockquote"))
    }

    @Test func aStoredSnapshotRestoresTheDraftAfterARestart() async throws {
        let (_, session) = try await signedInApp()
        let store = snapshots()
        let request = ComposeRequest.new(accountID: session.id.rawValue)
        let first = try await model(request, session: session, store: store)
        first.addRecipients("grace@example.test", to: .to)
        first.subject = "Plan"
        first.setBody(html: "<div>Draft text</div>", text: "Draft text")
        store.save(try #require(first.makeDraft()), for: request.id, account: request.accountID)

        let restored = try await model(request, session: session, store: store)
        #expect(restored.subject == "Plan")
        #expect(restored.to.map(\.address.email) == ["grace@example.test"])
        #expect(restored.textBody == "Draft text")
        store.remove(request.id, account: request.accountID)
        #expect(store.load(request.id, account: request.accountID) == nil)
    }

    @Test func onlyIdentitiesThatMaySendCanBePicked() async throws {
        let (_, session) = try await signedInApp()
        let composer = try await model(.new(accountID: session.id.rawValue), session: session)
        let senders = composer.identities.map(\.email)
        #expect(senders.contains("ada@example.test"))
        #expect(senders.contains("sales@example.test"))
        #expect(!senders.contains("support@example.test"))
        let sales = try #require(composer.identities.first { $0.email == "sales@example.test" })
        composer.selectIdentity(sales.id)
        #expect(composer.sendsOnBehalf)
    }

    @Test func sendingShowsTheUndoStateAndUndoGoesBackToEditing() async throws {
        let (_, session) = try await signedInApp()
        let composer = try await model(.new(accountID: session.id.rawValue), session: session)
        #expect(!composer.canSend)
        #expect(composer.issues == [.noRecipient])
        #expect(ComposerIssueText.explanation(for: composer.issues) != nil)
        composer.addRecipients("grace@example.test", to: .to)
        composer.subject = "Hello"
        #expect(composer.canSend)
        await composer.send()
        guard case .sending = composer.sendState else {
            Issue.record("Expected the sending state, got \(composer.sendState)")
            return
        }
        #expect(await composer.cancelSend())
        #expect(composer.sendState == .editing)
        composer.close()
    }

    @Test func theComposerWindowShowsTheReplyWithoutChangingItsBody() async throws {
        let (app, session) = try await signedInApp()
        let request = ComposeRequest.answering(.reply, emailID: "m4", accountID: session.id.rawValue)
        let composer = try await model(request, session: session)
        let html = composer.htmlBody
        let view = ComposerView(model: composer, request: request, snapshots: snapshots()).environment(app)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.setContentSize(NSSize(width: 700, height: 600))
        window.orderFront(nil)
        defer { window.close() }
        // Opening the draft is not an edit: the editor must not write its own version of the body back.
        try await Task.sleep(for: .milliseconds(600))
        #expect(composer.htmlBody == html)
        #expect(composer.to.map(\.address.email) == ["grace@example.test"])
        #expect(window.contentView?.fittingSize.width ?? 0 > 0)
    }

    @Test func requestsSurviveARestartThroughCodable() throws {
        let request = ComposeRequest.answering(.replyAll, emailID: "m1", accountID: "u-ada", seedText: "Hi")
        let data = try JSONEncoder().encode(request)
        #expect(try JSONDecoder().decode(ComposeRequest.self, from: data) == request)
    }
}

/// HTML in, text in the editor, HTML out.
@MainActor
@Suite("Rich text")
struct RichTextTests {
    private let context = EnvironmentValues().fontResolutionContext

    @Test func readsBlocksListsQuotesAndInlineStyles() {
        let html = """
            <p>Hello <b>bold</b> and <i>it</i> <u>u</u> <s>s</s> <a href="https://example.com/x?a=1&amp;b=2">link</a></p>\
            <ul><li>one</li><li>two</li></ul><blockquote type="cite"><p>quoted &lt;text&gt;</p></blockquote>
            """
        let text = RichText.attributed(fromHTML: html)
        #expect(RichText.plain(from: text) == "Hello bold and it u s link\n\n• one\n• two\n> quoted <text>")
    }

    @Test func writesTheInlineStylesBack() {
        let html = """
            <p>Hello <b>bold</b> and <i>it</i> <u>u</u> <s>s</s> <a href="https://example.com/x?a=1&amp;b=2">link</a></p>\
            <ul><li>one</li><li>two</li></ul><blockquote type="cite"><p>quoted</p></blockquote>
            """
        let output = RichText.html(from: RichText.attributed(fromHTML: html), context: context)
        #expect(output.contains("<b>bold</b>"))
        #expect(output.contains("<i>it</i>"))
        #expect(output.contains("<u>u</u>"))
        #expect(output.contains("<s>s</s>"))
        #expect(output.contains(#"<a href="https://example.com/x?a=1&amp;b=2">link</a>"#))
        #expect(output.contains("<ul><li>one</li><li>two</li></ul>"))
        #expect(output.contains(#"<blockquote type="cite"><div>quoted</div></blockquote>"#))
    }

    @Test func aNumberedListAndNestedQuotesComeFromTheTextMarkers() {
        let text = AttributedString("1. first\n2. second\n>> deep\n> shallow\nplain & <tag>")
        let output = RichText.html(from: text, context: context)
        #expect(output == "<ol><li>first</li><li>second</li></ol><blockquote type=\"cite\"><blockquote type=\"cite\"><div>deep</div></blockquote><div>shallow</div></blockquote><div>plain &amp; &lt;tag&gt;</div>")
    }

    @Test func scriptsStylesAndUnsafeLinksDoNotSurvive() {
        let html = #"<style>p{color:red}</style><script>alert(1)</script><p>Hi <a href="javascript:alert(1)">there</a></p>"#
        let text = RichText.attributed(fromHTML: html)
        #expect(RichText.plain(from: text) == "Hi there")
        #expect(!RichText.html(from: text, context: context).contains("href"))
        #expect(!RichText.html(from: text, context: context).contains("alert"))
    }

    @Test func theSignatureKeepsItsSeparatorAndALeadingBlankLineStaysForTyping() {
        let html = "<p><br></p><div data-tm-signature=\"1\">-- <br>Ada<br>Tarle Mail</div>"
        let text = RichText.attributed(fromHTML: html)
        #expect(RichText.plain(from: text) == "\n\n-- \nAda\nTarle Mail")
    }
}
