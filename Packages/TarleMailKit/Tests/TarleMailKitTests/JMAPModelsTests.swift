import XCTest
@testable import TarleMailKit

final class JMAPModelsTests: XCTestCase {
    func testSessionDecodesAccount() throws {
        let json = #"{"apiUrl":"https://mail.example.com/jmap/api","primaryAccounts":{"urn:ietf:params:jmap:mail":"u_123"}}"#
        let model = try JSONDecoder().decode(JMAPSession.self, from: Data(json.utf8))
        XCTAssertEqual(model.mailAccountID, "u_123")
    }

    func testMailboxRoleLocalization() throws {
        let json = #"{"id":"m_1~inbox","name":"Inbox","parentId":"m_1","role":"inbox","unreadEmails":3}"#
        let model = try JSONDecoder().decode(Mailbox.self, from: Data(json.utf8))
        XCTAssertEqual(model.displayName, "Posteingang")
    }

    func testHTTPForbiddenForRemoteHosts() throws {
        XCTAssertThrowsError(try MailServer(baseURL: URL(string: "http://example.com")!,
                                             email: "a@example.com", appPassword: "sample"))
    }

    func testPlainTextBodyValues() throws {
        let json = #"{"id":"email_1","subject":"Test","textBody":[{"partId":"1"}],"bodyValues":{"1":{"value":"Nachricht","isTruncated":false}}}"#
        let model = try JSONDecoder().decode(MailMessage.self, from: Data(json.utf8))
        XCTAssertEqual(model.plainText, "Nachricht")
    }
}
