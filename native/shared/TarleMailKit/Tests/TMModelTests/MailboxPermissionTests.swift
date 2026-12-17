import Testing
@testable import TMModel

@Suite("MailboxPermission")
struct MailboxPermissionTests {
    struct Expectation: Sendable {
        let permission: MailboxPermission
        let raw: String
        let rank: Int
        let read: Bool
        let send: Bool
        let sendAs: Bool
        let manage: Bool
    }

    static let expectations: [Expectation] = [
        .init(permission: .readOnly, raw: "read_only", rank: 1, read: true, send: false, sendAs: false, manage: false),
        .init(permission: .sendOnBehalf, raw: "send_on_behalf", rank: 2, read: true, send: true, sendAs: false, manage: false),
        .init(permission: .sendAs, raw: "send_as", rank: 3, read: true, send: true, sendAs: true, manage: false),
        .init(permission: .fullAccess, raw: "full_access", rank: 4, read: true, send: true, sendAs: true, manage: true),
    ]

    @Test(arguments: expectations)
    func capabilities(e: Expectation) {
        #expect(e.permission.rawValue == e.raw)
        #expect(MailboxPermission(rawValue: e.raw) == e.permission)
        #expect(e.permission.rank == e.rank)
        #expect(e.permission.canRead == e.read)
        #expect(e.permission.canSend == e.send)
        #expect(e.permission.canSendAs == e.sendAs)
        #expect(e.permission.canManage == e.manage)
    }

    @Test func ordering() {
        #expect(MailboxPermission.readOnly < .sendOnBehalf)
        #expect(MailboxPermission.sendOnBehalf < .sendAs)
        #expect(MailboxPermission.sendAs < .fullAccess)
        #expect(MailboxPermission.allCases.sorted() == MailboxPermission.allCases)
    }

    @Test func unknownRawValueIsNil() {
        #expect(MailboxPermission(rawValue: "owner") == nil)
    }
}
