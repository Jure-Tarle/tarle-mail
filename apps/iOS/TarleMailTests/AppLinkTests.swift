import Foundation
import Testing
import TMMailContent
import TMModel
@testable import TarleMail

/// What the links `tarlemail://` and `mailto:` ask for (plans/02 section 2).
@Suite("App links")
struct AppLinkTests {
    private func parse(_ text: String) -> AppLink? {
        URL(string: text).flatMap(AppLink.parse)
    }

    /// The composer fields a compose request carries, read the way the composer reads them.
    private func fields(_ link: AppLink?) throws -> MailtoComponents {
        guard case .compose(.mailto(let text))? = link, let url = URL(string: text) else {
            throw Failure.notACompose
        }
        let decision = LinkPolicy(allowsCalls: true).decide(url: url)
        guard case .compose(let components) = decision else { throw Failure.notACompose }
        return components
    }

    private enum Failure: Error { case notACompose }

    @Test func composeLinkCarriesRecipientsSubjectAndBody() throws {
        let link = parse("tarlemail://compose?to=ada@example.com,grace@example.com&cc=lin@example.com&subject=Plan%20B&body=Hello%0AWorld")
        let components = try fields(link)
        #expect(components.to == ["ada@example.com", "grace@example.com"])
        #expect(components.cc == ["lin@example.com"])
        #expect(components.subject == "Plan B")
        #expect(components.body == "Hello\nWorld")
    }

    @Test func composeLinkWithoutFieldsOpensAnEmptyComposer() throws {
        let components = try fields(parse("tarlemail://compose"))
        #expect(components.to.isEmpty && components.subject == nil && components.body == nil)
    }

    @Test func composeLinkCannotInjectHeaders() throws {
        let components = try fields(parse("tarlemail://compose?to=a@example.com&subject=Hi%0D%0ABcc:%20x@example.com"))
        #expect(components.subject == "Hi  Bcc: x@example.com")
        #expect(components.bcc.isEmpty)
    }

    @Test func mailtoStaysAComposeLink() throws {
        let components = try fields(parse("mailto:grace@example.com?subject=Hello"))
        #expect(components.to == ["grace@example.com"] && components.subject == "Hello")
    }

    @Test func driveLinkNamesAnItem() {
        #expect(parse("tarlemail://drive/item/d-projects") == .drive(itemID: "d-projects"))
        #expect(parse("TarleMail://Drive/item/abc%20def") == .drive(itemID: "abc def"))
    }

    @Test func driveLinkWithoutItemOpensTheTab() {
        #expect(parse("tarlemail://drive") == .drive(itemID: nil))
        #expect(parse("tarlemail://drive/") == .drive(itemID: nil))
    }

    @Test func malformedDriveLinksAreIgnored() {
        #expect(parse("tarlemail://drive/item") == nil)
        #expect(parse("tarlemail://drive/item/") == nil)
        #expect(parse("tarlemail://drive/folder/x") == nil)
        #expect(parse("tarlemail://drive/item/a/b") == nil)
        #expect(parse("https://example.com/drive/item/x") == nil)
    }

    @Test func mailboxAndMessageLinksStillParse() {
        let link = parse("tarlemail://account/acct-ada/mailbox/mb-personal~inbox/email/e2")
        guard case .mail(let deepLink)? = link else {
            Issue.record("not a mail link")
            return
        }
        #expect(deepLink.account.rawValue == "acct-ada" && deepLink.emailID == "e2")
        #expect(parse("tarlemail://account/acct-ada") == nil)
        #expect(parse("tarlemail://elsewhere/x") == nil)
    }
}
