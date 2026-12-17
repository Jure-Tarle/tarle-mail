import Foundation
import Testing
@testable import TMServerAPI

// Samples come from docs/native-api-b5.md and src/lib/contacts/handlers.ts of the web repo (branch native-api).

private let contactsPath = "/api/v1/contacts"

private let contactJSON = #"""
{"id":"ct_1","userId":"usr_1","email":"dana@example.com","displayName":"Dana Smith","source":"manual","blocked":false,
 "remoteContentAllowed":true,"lastSeenAt":"2026-11-01T09:30:00.000Z","createdAt":"2026-10-01T08:00:00.000Z","hasAvatar":true}
"""#

private func expectDana(_ contact: Contact) {
    #expect(contact.id == "ct_1" && contact.userId == "usr_1" && contact.email == "dana@example.com")
    #expect(contact.displayName == "Dana Smith" && contact.source == .manual && !contact.blocked)
    #expect(contact.remoteContentAllowed && contact.hasAvatar)
    #expect(contact.lastSeenAt == date("2026-11-01T09:30:00.000Z") && contact.createdAt == date("2026-10-01T08:00:00.000Z"))
}

let contactsCases: [APICase] = [
    APICase(
        name: "contacts.list", method: "GET", path: contactsPath, query: ["mailboxId": "mb_1", "q": "smi", "limit": "50"],
        response: #"{"contacts":[\#(contactJSON)]}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let contacts = try await client.contacts.list(mailboxID: "mb_1", query: "smi", limit: 50)
            #expect(contacts.count == 1)
            expectDana(try #require(contacts.first))
        }),
    APICase(
        name: "contacts.get", method: "GET", path: contactsPath, query: ["mailboxId": "mb_1", "address": "new@example.com"],
        response: #"{"contact":{"email":"new@example.com","displayName":null,"hasAvatar":false,"source":null,"blocked":false,"lastSeenAt":null}}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let contact = try await client.contacts.contact(mailboxID: "mb_1", address: "new@example.com")
            #expect(contact.email == "new@example.com" && contact.id == nil && contact.source == nil)
            #expect(!contact.blocked && !contact.hasAvatar && contact.lastSeenAt == nil && contact.displayName == nil)
        }),
    APICase(
        name: "contacts.create", method: "POST", path: contactsPath,
        body: #"{"mailboxId":"mb_1","address":"dana@example.com","displayName":"Dana Smith"}"#,
        response: #"{"contact":\#(contactJSON)}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            expectDana(try await client.contacts.create(mailboxID: "mb_1", address: "dana@example.com", displayName: "Dana Smith"))
        }),
    APICase(
        name: "contacts.create.withoutName", method: "POST", path: contactsPath,
        body: #"{"mailboxId":"mb_1","address":"dana@example.com"}"#,
        response: #"{"contact":\#(contactJSON)}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            _ = try await client.contacts.create(mailboxID: "mb_1", address: "dana@example.com")
        }),
    APICase(
        name: "contacts.update", method: "PATCH", path: contactsPath,
        body: #"{"mailboxId":"mb_1","address":"dana@example.com","displayName":"Dana S."}"#,
        response: #"{"contact":\#(contactJSON)}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            expectDana(try await client.contacts.update(mailboxID: "mb_1", address: "dana@example.com", displayName: "Dana S."))
        }),
    APICase(
        name: "contacts.delete", method: "DELETE", path: contactsPath, query: ["mailboxId": "mb_1", "address": "dana@example.com"],
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            try await client.contacts.delete(mailboxID: "mb_1", address: "dana@example.com")
        }),
    APICase(
        name: "contacts.search", method: "GET", path: "\(contactsPath)/search", query: ["mailboxId": "mb_1", "q": "da", "limit": "5"],
        response: #"{"contacts":[\#(contactJSON)]}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let contacts = try await client.contacts.search(query: "da", mailboxID: "mb_1", limit: 5)
            expectDana(try #require(contacts.first))
        }),
    APICase(
        name: "contacts.search.defaultLimit", method: "GET", path: "\(contactsPath)/search", query: ["mailboxId": "mb_1", "q": ""],
        response: #"{"contacts":[]}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.contacts.search(query: "", mailboxID: "mb_1").isEmpty)
        }),
    APICase(
        name: "contacts.block", method: "POST", path: "\(contactsPath)/block",
        body: #"{"mailboxId":"mb_1","address":"spam@example.com"}"#,
        response: #"{"contact":{"email":"spam@example.com","blocked":true}}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let contact = try await client.contacts.block(mailboxID: "mb_1", address: "spam@example.com")
            #expect(contact.email == "spam@example.com" && contact.blocked && contact.id == nil)
        }),
    APICase(
        name: "contacts.unblock", method: "DELETE", path: "\(contactsPath)/block",
        query: ["mailboxId": "mb_1", "address": "spam@example.com"],
        response: #"{"contact":{"email":"spam@example.com","blocked":false}}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let contact = try await client.contacts.unblock(mailboxID: "mb_1", address: "spam@example.com")
            #expect(!contact.blocked)
        }),
    APICase(
        name: "contacts.avatar", method: "GET", path: "\(contactsPath)/avatar",
        query: ["mailboxId": "mb_1", "address": "dana@example.com"], response: "PNGDATA", idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.contacts.avatar(mailboxID: "mb_1", address: "dana@example.com") == Data("PNGDATA".utf8))
        }),
    APICase(
        name: "contacts.avatar.preview", method: "GET", path: "\(contactsPath)/avatar",
        query: ["mailboxId": "mb_1", "address": "dana@example.com", "variant": "preview"], response: "SMALL", idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.contacts.avatar(mailboxID: "mb_1", address: "dana@example.com", preview: true) == Data("SMALL".utf8))
        }),
]
