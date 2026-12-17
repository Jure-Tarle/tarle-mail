import Foundation
import Testing
import TMServerAPI
@testable import TMFeatures

private func contactJSON(_ email: String, name: String?, blocked: Bool = false, id: String = "ct") -> String {
    let displayName = name.map { "\"\($0)\"" } ?? "null"
    return """
        {"id":"\(id)_\(email)","userId":"u1","email":"\(email)","displayName":\(displayName),"source":"manual","blocked":\(blocked),
         "remoteContentAllowed":false,"lastSeenAt":null,"createdAt":"2026-10-01T08:00:00Z","hasAvatar":false}
        """
}

private func list(_ contacts: String...) -> String {
    #"{"contacts":[\#(contacts.joined(separator: ","))]}"#
}

@MainActor
struct ContactsModelTests {
    private let path = "/api/v1/contacts"

    private func make(_ answer: String? = nil) async throws -> (Fixture, ContactsModel) {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", path, answer ?? list(contactJSON("anna@example.com", name: "Anna"), contactJSON("bob@example.com", name: nil)))
        return (f, ContactsModel(session: f.session))
    }

    // MARK: Loading and search

    @Test func theFirstLoadPicksThePrimaryMailbox() async throws {
        let (f, model) = try await make()
        #expect(model.state == .loading)

        await model.load()

        #expect(model.state == .loaded && model.mailboxID == "mb1" && model.canManage)
        #expect(model.mailboxes.map(\.id) == ["mb1", "mb2"])
        #expect(model.contacts.map(\.email) == ["anna@example.com", "bob@example.com"])
        #expect(f.http.requests("GET", path).first?.url.query?.contains("mailboxId=mb1") == true)
    }

    @Test func aSearchSendsTheTrimmedQuery() async throws {
        let (f, model) = try await make()
        await model.load(query: "  ann ")
        let query = try #require(f.http.requests("GET", path).first?.url.query)
        #expect(query.contains("q=ann") && !query.contains("q=%20"))

        await model.load(query: "   ")
        #expect(f.http.requests("GET", path).last?.url.query?.contains("q=") == false)
    }

    @Test func aSharedMailboxIsReadOnly() async throws {
        let (_, model) = try await make()
        await model.select(mailbox: "mb2", query: "")
        #expect(model.mailboxID == "mb2" && !model.canManage)
        #expect(await model.setBlocked(true, address: "anna@example.com") == .forbidden)
        #expect(await model.save(address: "new@example.com", name: "New", isNew: true) == .forbidden)
    }

    @Test func titleFallsBackToTheAddress() async throws {
        let (_, model) = try await make()
        await model.load()
        #expect(model.contacts.map(\.title) == ["Anna", "bob@example.com"])
        #expect(model.contact(address: "ANNA@example.com")?.email == "anna@example.com")
        #expect(model.contact(address: "nobody@example.com") == nil)
    }

    @Test func anAccountWithoutMailboxesIsAnEmptyList() async throws {
        let full = profileJSON()
        let profile = String(full[..<full.range(of: "\"mailboxes\":")!.lowerBound]) + "\"mailboxes\":[]}"
        let f = try await Fixture.make(profile: profile)
        let model = ContactsModel(session: f.session)
        await model.load()
        #expect(model.state == .loaded && model.contacts.isEmpty && model.mailboxID == nil)
    }

    @Test func loadsTheProfileFirstWhenItIsMissing() async throws {
        let f = try await Fixture.make()
        f.http.json("GET", "/api/v1/me", profileJSON())
        f.http.json("GET", path, list(contactJSON("anna@example.com", name: "Anna")))
        let model = ContactsModel(session: f.session)
        await model.load()
        #expect(model.state == .loaded && model.contacts.count == 1)
    }

    @Test func aFailedLoadIsAStateUnlessOfflineWithAListToKeep() async throws {
        let (f, model) = try await make()
        f.http.fail("GET", path, .transport(.notConnectedToInternet))
        await model.load()
        #expect(model.state == .failed(.offline))

        f.http.json("GET", path, list(contactJSON("anna@example.com", name: "Anna")))
        await model.load()
        #expect(model.state == .loaded)

        // Offline after a good load keeps the list on screen; any other failure replaces it.
        f.http.fail("GET", path, .transport(.notConnectedToInternet))
        await model.load()
        #expect(model.state == .loaded && model.contacts.count == 1)
        f.http.fail("GET", path, .forbidden(body: Data()))
        await model.load()
        #expect(model.state == .failed(.forbidden))
    }

    // MARK: Changes

    @Test func addingAContactKeepsTheListSorted() async throws {
        let (f, model) = try await make()
        await model.load()
        f.http.json("POST", path, #"{"contact":\#(contactJSON("aaron@example.com", name: "Aaron"))}"#)

        #expect(await model.save(address: "aaron@example.com", name: " Aaron ", isNew: true) == nil)

        #expect(model.contacts.map(\.title) == ["Aaron", "Anna", "bob@example.com"])
        let body = try jsonBody(f.http.requests("POST", path).first)
        #expect(body["displayName"] as? String == "Aaron" && body["mailboxId"] as? String == "mb1")
    }

    @Test func renamingChangesTheRowInPlace() async throws {
        let (f, model) = try await make()
        await model.load()
        f.http.json("PATCH", path, #"{"contact":\#(contactJSON("anna@example.com", name: "Anna B."))}"#)

        #expect(await model.save(address: "anna@example.com", name: "Anna B.", isNew: false) == nil)

        #expect(model.contacts.map(\.title) == ["Anna B.", "bob@example.com"])
    }

    @Test func blockAndUnblockKeepTheFieldsTheAnswerLeavesOut() async throws {
        let (f, model) = try await make()
        await model.load()
        f.http.json("POST", "\(path)/block", #"{"contact":{"email":"anna@example.com","blocked":true}}"#)
        f.http.json("DELETE", "\(path)/block", #"{"contact":{"email":"anna@example.com","blocked":false}}"#)

        #expect(await model.setBlocked(true, address: "anna@example.com") == nil)
        let blocked = try #require(model.contact(address: "anna@example.com"))
        #expect(blocked.blocked && blocked.displayName == "Anna" && blocked.id == "ct_anna@example.com")

        #expect(await model.setBlocked(false, address: "anna@example.com") == nil)
        #expect(model.contact(address: "anna@example.com")?.blocked == false)
    }

    @Test func deletingRemovesTheRow() async throws {
        let (f, model) = try await make()
        await model.load()
        f.http.json("DELETE", path, "{}")

        #expect(await model.delete(address: "anna@example.com") == nil)

        #expect(model.contacts.map(\.email) == ["bob@example.com"])
    }

    @Test func aHiddenMailboxIsExplainedInsteadOfNotFound() async throws {
        let (f, model) = try await make()
        await model.load()
        f.http.fail("DELETE", path, .notFound(body: Data()))
        f.http.fail("POST", "\(path)/block", .notFound(body: Data()))

        let expected = LoadFailure.failed(String(localized: "You need full access to this mailbox to change its contacts."))
        #expect(await model.delete(address: "anna@example.com") == expected)
        #expect(await model.setBlocked(true, address: "anna@example.com") == expected)
        #expect(model.contacts.count == 2)
    }

    @Test func otherChangeFailuresPassThrough() async throws {
        let (f, model) = try await make()
        await model.load()
        f.http.fail("POST", "\(path)/block", .transport(.notConnectedToInternet))
        #expect(await model.setBlocked(true, address: "anna@example.com") == .offline)
        #expect(model.contact(address: "anna@example.com")?.blocked == false)
    }
}
