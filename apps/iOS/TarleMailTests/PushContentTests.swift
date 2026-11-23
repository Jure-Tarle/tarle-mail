import CryptoKit
import Foundation
import Testing
import TMPush
@testable import TarleMail

/// The decrypt path of the Notification Service Extension (`PushNotificationProcessor`) against the test vector that
/// `shared/TarleMailKit/Tests/TMPushTests/make-vector.mjs` made from the server's `encryptPreview`.
@Suite("Push notification content")
struct PushContentTests {
    private static let privateKey = "FRkWYflHCRHEcYzrH3VczAcsHUIhiib6290ojJuOFzI="
    private static let enc = EncryptedPreview(
        epk: "BDuGReWaU7vKOSS5Z8X1JnkoWMTqSsEOhcvUi7kTRlNg+CHJ4D1Zy/Fpz1SvHk/FPk8j8iJeroSMKqdQwqVinhA=",
        salt: "OQ/6mo5qZ8eQeq0mC2STNA==",
        iv: "B5q3vUzBIC0N72Bd",
        ct: "TfF0TXV4bttg6ZeqPF4D6AIJworkmfMAL/gfV/5+f3RK1ZqyKQIQnW3QdJMs5nIJi3s3I3BtrZZHO2Kc8hNgKCaL/gRHMSevxPpX6DysV9XQ5V3P8VjbrxM8udJt9RZrijkn3XTje4vtBCkyUo9ITS6yjd0ElgZ7K9rzZSjZw/JL3fyGdgI/VDDJeNuPogE3GPIeIxIisAyGI1E="
    )

    private func deviceKey() -> PushPrivateKey? {
        (try? P256.KeyAgreement.PrivateKey(rawRepresentation: Data(base64Encoded: Self.privateKey)!)).map(PushPrivateKey.software)
    }

    private func userInfo(enc: EncryptedPreview?, threadID: String? = "mb-personal~inbox", version: Int? = 1) -> [AnyHashable: Any] {
        var mf: [String: Any] = ["accountId": "acct-ada", "mailboxId": "mb-personal~inbox"]
        if let version { mf["v"] = version }
        if let enc { mf["enc"] = ["epk": enc.epk, "salt": enc.salt, "iv": enc.iv, "ct": enc.ct] }
        var aps: [String: Any] = ["mutable-content": 1, "alert": ["title": "Tarle Mail", "body": "New message"]]
        if let threadID { aps["thread-id"] = threadID }
        return ["aps": aps, "mf": mf]
    }

    @Test func decryptsTheServerVectorIntoSenderAndSubject() {
        let content = PushNotificationProcessor.content(
            userInfo: userInfo(enc: Self.enc), previewsEnabled: true, key: deviceKey)
        #expect(content?.title == "Ada Lovelace")
        #expect(content?.body == "Analytical Engine: Notes")
        #expect(content?.messageID == "msg_01HZX3VECTOR")
    }

    @Test func groupsByMailboxThread() {
        let content = PushNotificationProcessor.content(userInfo: userInfo(enc: Self.enc), previewsEnabled: true, key: deviceKey)
        #expect(content?.threadIdentifier == "mb-personal~inbox")
        // Without `thread-id` the mailbox id groups.
        let fallback = PushNotificationProcessor.content(
            userInfo: userInfo(enc: Self.enc, threadID: nil), previewsEnabled: true, key: deviceKey)
        #expect(fallback?.threadIdentifier == "mb-personal~inbox")
    }

    @Test func tapOpensTheConversationOfTheMessage() throws {
        let content = try #require(
            PushNotificationProcessor.content(userInfo: userInfo(enc: Self.enc), previewsEnabled: true, key: deviceKey))
        let link = try #require(content.userInfo[NotificationRoute.Key.link].flatMap(URL.init(string:)))
        let parsed = try #require(DeepLink.parse(link))
        #expect(parsed.account.rawValue == "acct-ada")
        #expect(parsed.selection == .mailbox("mb-personal~inbox"))
        #expect(parsed.emailID == "msg_01HZX3VECTOR")
    }

    @Test func previewsOffShowsOnlyNewMessage() {
        let content = PushNotificationProcessor.content(userInfo: userInfo(enc: Self.enc), previewsEnabled: false, key: deviceKey)
        #expect(content?.title == "Tarle Mail")
        #expect(content?.body == "New message")
        #expect(content?.messageID == nil)
        #expect(content?.userInfo[NotificationRoute.Key.email] == nil)
    }

    @Test func noEncryptedPreviewShowsOnlyNewMessage() {
        let content = PushNotificationProcessor.content(userInfo: userInfo(enc: nil), previewsEnabled: true, key: deviceKey)
        #expect(content?.body == "New message")
    }

    @Test func missingKeyShowsOnlyNewMessage() {
        let content = PushNotificationProcessor.content(userInfo: userInfo(enc: Self.enc), previewsEnabled: true, key: { nil })
        #expect(content?.body == "New message")
        #expect(content?.title == "Tarle Mail")
    }

    @Test func wrongKeyAndTamperedCiphertextNeverShowContent() {
        let other = PushPrivateKey.software(P256.KeyAgreement.PrivateKey())
        let wrong = PushNotificationProcessor.content(userInfo: userInfo(enc: Self.enc), previewsEnabled: true, key: { other })
        #expect(wrong?.body == "New message")
        var bytes = Data(base64Encoded: Self.enc.ct)!
        bytes[3] ^= 0x01
        let tampered = EncryptedPreview(epk: Self.enc.epk, salt: Self.enc.salt, iv: Self.enc.iv, ct: bytes.base64EncodedString())
        let content = PushNotificationProcessor.content(userInfo: userInfo(enc: tampered), previewsEnabled: true, key: deviceKey)
        #expect(content?.body == "New message")
        #expect(content?.title == "Tarle Mail")
    }

    @Test func aPayloadOfAnotherKindIsLeftAlone() {
        #expect(PushNotificationProcessor.content(userInfo: ["aps": ["alert": "x"]], previewsEnabled: true, key: deviceKey) == nil)
        #expect(PushNotificationProcessor.content(userInfo: userInfo(enc: Self.enc, version: 2), previewsEnabled: true, key: deviceKey) == nil)
    }
}

@Suite("Notified messages")
struct NotifiedMessagesTests {
    @Test func remembersPerAccount() {
        let notified = NotifiedMessages(defaults: isolatedDefaults())
        #expect(!notified.contains("m1", account: "a"))
        notified.insert("m1", account: "a")
        #expect(notified.contains("m1", account: "a"))
        #expect(!notified.contains("m1", account: "b"))
    }

    @Test func theOldestFallOutBeyondTheCapacity() {
        let notified = NotifiedMessages(defaults: isolatedDefaults())
        for index in 0..<(NotifiedMessages.capacity + 5) { notified.insert("m\(index)", account: "a") }
        #expect(!notified.contains("m0", account: "a"))
        #expect(notified.contains("m5", account: "a"))
        #expect(notified.contains("m\(NotifiedMessages.capacity + 4)", account: "a"))
    }

    @Test func routeLinkRoundTripsOddIds() throws {
        let url = try #require(NotificationRoute.link(account: "acct 1", mailbox: "mb~f~a b", email: "e 1"))
        let parsed = try #require(DeepLink.parse(url))
        #expect(parsed.account.rawValue == "acct 1")
        #expect(parsed.selection == .mailbox("mb~f~a b"))
        #expect(parsed.emailID == "e 1")
    }
}
