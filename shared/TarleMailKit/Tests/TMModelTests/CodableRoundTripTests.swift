import Foundation
import Testing
@testable import TMModel

@Suite("Codable round trips")
struct CodableRoundTripTests {
    private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try JSONDecoder().decode(T.self, from: encoder.encode(value))
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func account() throws {
        let account = Account(
            id: AccountID(rawValue: "mb1"), serverURL: URL(string: "https://mail.example.com")!, email: "a@example.com",
            displayName: "A", keyKind: .device, scopes: ["jmap", "drive"]
        )
        #expect(try roundTrip(account) == account)
    }

    @Test func accountIDEncodesAsPlainString() throws {
        let data = try JSONEncoder().encode([AccountID(rawValue: "mb1")])
        #expect(String(decoding: data, as: UTF8.self) == "[\"mb1\"]")
    }

    @Test func mailboxAndPermission() throws {
        let rights = MailboxRights(
            mayReadItems: true, mayAddItems: false, mayRemoveItems: false, maySetSeen: false, maySetKeywords: false,
            mayCreateChild: false, mayRename: false, mayDelete: false, maySubmit: false
        )
        let mailbox = Mailbox(id: "mb1~inbox", name: "Inbox", parentId: "mb1", role: .inbox, sortOrder: 1, totalEmails: 3, unreadEmails: 1, myRights: rights)
        #expect(try roundTrip(mailbox) == mailbox)
        let shared = AccessibleMailbox(id: "mb2", displayName: "Team", permission: .sendOnBehalf, type: .shared, isPrimary: false)
        #expect(try roundTrip(shared) == shared)
    }

    @Test func emailDetail() throws {
        let summary = EmailSummary(
            id: "e1", threadId: "t1", mailboxIds: ["mb1~inbox"], keywords: [.seen, .flagged, Keyword(rawValue: "custom")],
            from: [EmailAddress(name: "A", email: "a@example.com")], subject: "Hi", receivedAt: now, preview: "Hello"
        )
        let detail = EmailDetail(
            summary: summary, headers: [EmailHeader(name: "X-Test", value: "1")], textBody: "Hello", htmlBody: "<p>Hello</p>",
            attachments: [Attachment(blobId: BlobRef(kind: .attachment, id: "a1"), name: "f.pdf", type: "application/pdf", size: 10)]
        )
        #expect(try roundTrip(detail) == detail)
    }

    @Test func outboxItemKeepsPayload() throws {
        let draft = Draft(identityId: IdentityID(mailboxId: "mb1", address: "a@example.com"), subject: "S", messageId: "m1@example.com", updatedAt: now)
        let payloads: [OutboxPayload] = [
            .setKeywords(emailId: "e1", add: [.seen], remove: [.flagged]),
            .move(emailId: "e1", from: "mb1~inbox", to: "mb1~archive"),
            .delete(emailId: "e1"),
            .saveDraft(draft),
            .send(draft, sendAfter: now),
        ]
        for payload in payloads {
            let item = OutboxItem(payload: payload, createdAt: now, attempts: 2, state: .failed)
            #expect(try roundTrip(item) == item)
        }
        #expect(OutboxItem(payload: .delete(emailId: "e1"), createdAt: now).kind == .delete)
        #expect(OutboxItem(payload: .send(draft, sendAfter: now), createdAt: now).kind == .send)
    }

    @Test func driveAndAdmin() throws {
        let item = DriveItem(id: "d1", name: "Docs", isFolder: true, updatedAt: now, role: .view)
        #expect(try roundTrip(item) == item)
        let admin = AdminAccount(id: "u1", email: "a@example.com", role: .admin, isPrimaryAdmin: true)
        #expect(try roundTrip(admin) == admin)
        let domain = Domain(id: "dom1", name: "example.com", isVerified: true)
        #expect(try roundTrip(domain) == domain)
        #expect(UserRole(rawValue: "user") == .user)
        #expect(Set([DriveRole.owner, .edit, .view].map(\.rawValue)) == ["owner", "edit", "view"])
    }
}
