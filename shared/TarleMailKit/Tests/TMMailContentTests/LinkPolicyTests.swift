import Foundation
import Testing

@testable import TMMailContent

/// AC4: the scheme decision of the navigation rule, as a pure function.
struct LinkPolicyTests {
    struct Row: Sendable, CustomTestStringConvertible {
        let url: String
        let allowsCalls: Bool
        let expected: LinkDecision
        var testDescription: String { "\(url) calls=\(allowsCalls)" }
    }

    static let table: [Row] = [
        Row(url: "https://example.test/a?b=1", allowsCalls: false, expected: .openExternal(URL(string: "https://example.test/a?b=1")!)),
        Row(url: "HTTP://example.test/", allowsCalls: false, expected: .openExternal(URL(string: "HTTP://example.test/")!)),
        Row(url: "http://example.test", allowsCalls: true, expected: .openExternal(URL(string: "http://example.test")!)),
        Row(url: "https:///nohost", allowsCalls: false, expected: .block),
        Row(url: "mailto:anna@example.test", allowsCalls: false, expected: .compose(MailtoComponents(to: ["anna@example.test"], cc: [], bcc: []))),
        Row(url: "mailto:a@example.test,b@example.test?cc=c@example.test&bcc=d@example.test&subject=Hi%20there&body=Line1%0ALine2", allowsCalls: true,
            expected: .compose(MailtoComponents(to: ["a@example.test", "b@example.test"], cc: ["c@example.test"], bcc: ["d@example.test"], subject: "Hi there", body: "Line1\nLine2"))),
        Row(url: "MAILTO:?to=x@example.test", allowsCalls: false, expected: .compose(MailtoComponents(to: ["x@example.test"], cc: [], bcc: []))),
        Row(url: "mailto:a@example.test?subject=Hi%0D%0ABcc:%20spy@example.test", allowsCalls: false,
            expected: .compose(MailtoComponents(to: ["a@example.test"], cc: [], bcc: [], subject: "Hi  Bcc: spy@example.test", body: nil))),
        Row(url: "mailto:a@example.test%0D%0Abcc:spy@example.test", allowsCalls: false, expected: .compose(MailtoComponents(to: [], cc: [], bcc: []))),
        Row(url: "tel:+49301234567", allowsCalls: true, expected: .confirmCall(URL(string: "tel:+49301234567")!)),
        Row(url: "tel:+49301234567", allowsCalls: false, expected: .block),
        Row(url: "tel:(030)%201234-567,1;2", allowsCalls: true, expected: .confirmCall(URL(string: "tel:(030)%201234-567,1;2")!)),
        Row(url: "tel:*21*+4930123%23", allowsCalls: true, expected: .block),
        Row(url: "tel:*%2321%23", allowsCalls: true, expected: .block),
        Row(url: "tel:%2A%2367%23", allowsCalls: true, expected: .block),
        Row(url: "tel:123+456", allowsCalls: true, expected: .block),
        Row(url: "http://xn--bcher-kva.example/pfad", allowsCalls: false, expected: .openExternal(URL(string: "http://xn--bcher-kva.example/pfad")!)),
        Row(url: "https://paypal.com@evil.example/login", allowsCalls: false, expected: .openExternal(URL(string: "https://paypal.com@evil.example/login")!)),
        Row(url: "http://user:secret@example.test:8080/", allowsCalls: false, expected: .openExternal(URL(string: "http://user:secret@example.test:8080/")!)),
        Row(url: "tel:", allowsCalls: true, expected: .block),
        Row(url: "tel:abc;rm", allowsCalls: true, expected: .block),
        Row(url: "javascript:alert(1)", allowsCalls: true, expected: .block),
        Row(url: "JavaScript:alert(1)", allowsCalls: false, expected: .block),
        Row(url: "vbscript:msgbox(1)", allowsCalls: true, expected: .block),
        Row(url: "data:text/html,<script>alert(1)</script>", allowsCalls: true, expected: .block),
        Row(url: "data:image/png;base64,AAAA", allowsCalls: true, expected: .block),
        Row(url: "file:///etc/passwd", allowsCalls: true, expected: .block),
        Row(url: "ftp://example.test/file", allowsCalls: true, expected: .block),
        Row(url: "sms:+49301234567", allowsCalls: true, expected: .block),
        Row(url: "facetime:+49301234567", allowsCalls: true, expected: .block),
        Row(url: "x-apple-reminder://x", allowsCalls: true, expected: .block),
        Row(url: "tarlemail://account/1", allowsCalls: true, expected: .block),
        Row(url: "cid:logo@mail", allowsCalls: true, expected: .block),
        Row(url: "about:blank", allowsCalls: true, expected: .block),
        Row(url: "blob:https://example.test/uuid", allowsCalls: true, expected: .block),
        Row(url: "/relative/path", allowsCalls: true, expected: .block),
        Row(url: "#fragment", allowsCalls: true, expected: .block),
    ]

    @Test(arguments: table)
    func decision(row: Row) throws {
        let url = try #require(URL(string: row.url), "fixture URL must parse")
        #expect(LinkPolicy(allowsCalls: row.allowsCalls).decide(url: url) == row.expected)
    }
}
