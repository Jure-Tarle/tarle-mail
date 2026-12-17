import Foundation
import Testing
@testable import TMPush

@Suite struct PushPayloadTests {
    private let encJSON = """
    {"epk":"e","salt":"s","iv":"i","ct":"c"}
    """

    private func json(mf: String, aps: String = #"{"alert":{"title":"Tarle Mail","body":"New message"},"mutable-content":1,"thread-id":"mbx_1"}"#) -> Data {
        Data(#"{"aps":\#(aps),"mf":\#(mf)}"#.utf8)
    }

    @Test func parsesPayloadWithEncFromJSON() throws {
        let payload = try PushPayload(json: json(mf: #"{"v":1,"accountId":"acc","mailboxId":"mbx_1","enc":\#(encJSON)}"#))
        #expect(payload.accountId == "acc")
        #expect(payload.mailboxId == "mbx_1")
        #expect(payload.threadId == "mbx_1")
        #expect(payload.enc == EncryptedPreview(epk: "e", salt: "s", iv: "i", ct: "c"))
    }

    @Test func payloadWithoutEncHasNilPreview() throws {
        let payload = try PushPayload(json: json(mf: #"{"v":1,"accountId":"acc","mailboxId":"mbx_1"}"#))
        #expect(payload.enc == nil)
    }

    @Test func parsesUserInfo() throws {
        let userInfo: [AnyHashable: Any] = [
            "aps": ["thread-id": "mbx_2", "mutable-content": 1],
            "mf": ["v": 1, "accountId": "acc", "mailboxId": "mbx_2", "enc": ["epk": "e", "salt": "s", "iv": "i", "ct": "c"]],
        ]
        let payload = try PushPayload(userInfo: userInfo)
        #expect(payload.mailboxId == "mbx_2")
        #expect(payload.threadId == "mbx_2")
        #expect(payload.enc?.ct == "c")
    }

    @Test func missingThreadIdIsNil() throws {
        let payload = try PushPayload(userInfo: ["mf": ["accountId": "a", "mailboxId": "m"]])
        #expect(payload.threadId == nil)
    }

    @Test func malformedPayloadsThrow() {
        #expect(throws: PushError.malformedPayload) { try PushPayload(userInfo: [:]) }
        #expect(throws: PushError.malformedPayload) { try PushPayload(userInfo: ["mf": ["accountId": "a"]]) }
        #expect(throws: PushError.malformedPayload) { try PushPayload(userInfo: ["mf": ["accountId": "", "mailboxId": "m"]]) }
        #expect(throws: PushError.malformedPayload) { try PushPayload(userInfo: ["mf": ["accountId": "a", "mailboxId": "m", "enc": ["epk": "e"]]]) }
        #expect(throws: PushError.malformedPayload) { try PushPayload(json: Data("not json".utf8)) }
        #expect(throws: PushError.malformedPayload) { try PushPayload(json: Data("[1]".utf8)) }
    }

    @Test func unknownVersionThrows() {
        #expect(throws: PushError.unsupportedVersion(2)) {
            try PushPayload(userInfo: ["mf": ["v": 2, "accountId": "a", "mailboxId": "m"]])
        }
    }

    @Test func serverShapedPayloadDecryptsEndToEnd() throws {
        let enc = NodeVector.enc
        let body = """
        {"aps":{"thread-id":"mbx_9"},"mf":{"v":1,"accountId":"acc","mailboxId":"mbx_9","enc":{"epk":"\(enc.epk)","salt":"\(enc.salt)","iv":"\(enc.iv)","ct":"\(enc.ct)"}}}
        """
        let payload = try PushPayload(json: Data(body.utf8))
        let preview = try PreviewDecryptor(key: try NodeVector.deviceKey()).decrypt(try #require(payload.enc))
        #expect(preview == NodeVector.preview)
    }
}
