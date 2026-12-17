import CryptoKit
import Foundation
import Testing
@testable import TMPush

@Suite struct PushKeyProviderTests {
    @Test func publicKeyExportIs65BytesWithUncompressedPrefix() throws {
        let provider = PushKeyProvider(store: InMemoryPushKeyStore(), preferSecureEnclave: false)
        let base64 = try provider.publicKeyBase64()
        let bytes = try #require(Data(base64Encoded: base64))
        #expect(bytes.count == 65)
        #expect(bytes.first == 0x04)
    }

    @Test func keyIsPersistedAndReloaded() throws {
        let store = InMemoryPushKeyStore()
        let provider = PushKeyProvider(store: store, preferSecureEnclave: false)
        #expect(try provider.existingKey() == nil)
        let first = try provider.publicKeyBase64()
        #expect(try PushKeyProvider(store: store, preferSecureEnclave: false).publicKeyBase64() == first)
        #expect(try provider.existingKey()?.publicKeyBase64 == first)
    }

    @Test func deleteRemovesKey() throws {
        let store = InMemoryPushKeyStore()
        let provider = PushKeyProvider(store: store, preferSecureEnclave: false)
        _ = try provider.loadOrCreateKey()
        try provider.deleteKey()
        #expect(try provider.existingKey() == nil)
    }

    @Test func corruptStoredKeyThrows() throws {
        let store = InMemoryPushKeyStore()
        try store.save(Data([9, 1, 2, 3]))
        #expect(throws: PushError.self) { try PushKeyProvider(store: store, preferSecureEnclave: false).existingKey() }
        try store.save(Data([2, 1, 2, 3]))
        #expect(throws: PushError.self) { try PushKeyProvider(store: store, preferSecureEnclave: false).existingKey() }
        try store.save(Data())
        #expect(throws: PushError.self) { try PushKeyProvider(store: store, preferSecureEnclave: false).existingKey() }
    }

    @Test func storedKeyDecryptsLikeTheOriginal() throws {
        let store = InMemoryPushKeyStore()
        let raw = try #require(Data(base64Encoded: NodeVector.devicePrivateKeyRaw))
        try store.save(Data([2]) + raw)
        let key = try #require(try PushKeyProvider(store: store, preferSecureEnclave: false).existingKey())
        #expect(try PreviewDecryptor(key: key).decrypt(NodeVector.enc) == NodeVector.preview)
    }
}
