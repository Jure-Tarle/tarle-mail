import Foundation
import Testing
@testable import TMModel

@Suite("MailboxRef")
struct MailboxRefTests {
    @Test func accountRoundTrip() {
        let ref = MailboxRef.account(mailboxId: "mb1")
        #expect(ref.encoded == "mb1")
        #expect(MailboxRef(encoded: "mb1") == ref)
    }

    @Test(arguments: SystemRole.allCases)
    func roleRoundTrip(role: SystemRole) {
        let ref = MailboxRef.role(mailboxId: "mb1", role: role)
        #expect(ref.encoded == "mb1~\(role.rawValue)")
        #expect(MailboxRef(encoded: ref.encoded) == ref)
    }

    @Test func folderRoundTrip() {
        let ref = MailboxRef.folder(mailboxId: "mb1", folderId: "f42")
        #expect(ref.encoded == "mb1~f~f42")
        #expect(MailboxRef(encoded: "mb1~f~f42") == ref)
    }

    @Test func systemRolesMatchServer() {
        #expect(SystemRole.allCases.map(\.rawValue) == ["inbox", "sent", "drafts", "archive", "junk", "trash"])
    }

    @Test(arguments: ["", "~", "mb1~", "mb1~spam", "mb1~INBOX", "~inbox", "mb1~f", "mb1~f~", "mb1~x~f1", "mb1~f~f1~extra", "mb1~inbox~x"])
    func malformedIsNil(id: String) {
        #expect(MailboxRef(encoded: id) == nil)
    }

    @Test func codableUsesStringForm() throws {
        let ref = MailboxRef.folder(mailboxId: "mb1", folderId: "f1")
        let data = try JSONEncoder().encode([ref])
        #expect(String(decoding: data, as: UTF8.self) == "[\"mb1~f~f1\"]")
        #expect(try JSONDecoder().decode([MailboxRef].self, from: data) == [ref])
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([MailboxRef].self, from: Data("[\"mb1~bogus\"]".utf8)) }
    }
}

@Suite("IdentityID")
struct IdentityIDTests {
    @Test func lowercasesAddressOnEncode() {
        let id = IdentityID(mailboxId: "mb1", address: "Jure@Example.COM")
        #expect(id.encoded == "mb1~jure@example.com")
        #expect(IdentityID(encoded: id.encoded) == id)
    }

    @Test func splitsAtFirstSeparator() {
        let id = IdentityID(encoded: "mb1~a~b@example.com")
        #expect(id?.mailboxId == "mb1")
        #expect(id?.address == "a~b@example.com")
    }

    @Test(arguments: ["", "mb1", "mb1~", "~a@example.com"])
    func malformedIsNil(id: String) {
        #expect(IdentityID(encoded: id) == nil)
    }
}

@Suite("BlobRef")
struct BlobRefTests {
    @Test(arguments: [("att~a1", BlobRef.Kind.attachment), ("msg~m1", .message), ("up~u1", .upload)])
    func roundTrip(encoded: String, kind: BlobRef.Kind) {
        let ref = BlobRef(encoded: encoded)
        #expect(ref == BlobRef(kind: kind, id: String(encoded.split(separator: "~")[1])))
        #expect(ref?.encoded == encoded)
    }

    @Test func idMayContainSeparator() {
        #expect(BlobRef(encoded: "att~a~1") == BlobRef(kind: .attachment, id: "a~1"))
    }

    @Test(arguments: ["", "att", "att~", "~a1", "blob~a1", "ATT~a1", "a1"])
    func malformedIsNil(id: String) {
        #expect(BlobRef(encoded: id) == nil)
    }
}
