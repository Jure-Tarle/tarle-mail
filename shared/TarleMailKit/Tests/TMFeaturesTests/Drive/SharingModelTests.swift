import Foundation
import Testing
import TMNetworking
import TMServerAPI
@testable import TMFeatures

@MainActor
struct SharingModelTests {
    private let shares = "\(driveBase)/items/f1/shares"
    private let link = "\(driveBase)/items/f1/link"

    private let anna = #"{"id":"s1","userId":"u2","name":"Anna","email":"anna@example.com","role":"view"}"#
    private let bob = #"{"id":"s2","userId":"u3","name":"Bob","email":"bob@example.com","role":"edit"}"#

    private func make(role: String = "owner", attachment: Bool = false) async throws -> (model: SharingModel, http: FakeHTTP) {
        let (session, _, http) = try await driveSession()
        http.json("GET", shares, #"{"shares":[\#(anna)],"linkToken":null}"#)
        let item = try decodeEntry(entryJSON("f1", "Plan.pdf", role: role, attachment: attachment))
        return (SharingModel(session: session, item: item), http)
    }

    @Test func listsTheSharesOfTheOwnersItem() async throws {
        let (model, _) = try await make()
        #expect(model.state == .loading)
        await model.load()
        #expect(model.state == .loaded)
        #expect(model.shares.map(\.email) == ["anna@example.com"])
        #expect(!model.isLinkEnabled && model.linkURL == nil && !model.linkNeverExpires)
    }

    @Test func onlyTheOwnerOfAFileCanShare() async throws {
        for (role, attachment) in [("edit", false), ("view", false), ("owner", true)] {
            let (model, http) = try await make(role: role, attachment: attachment)
            await model.load()
            #expect(model.state == .notOwner)
            #expect(await model.add(email: "x@example.com", role: .view) == false)
            #expect(http.requests("GET", shares).isEmpty && http.requests("POST", shares).isEmpty)
        }
    }

    @Test func addsAUserWithTheChosenRole() async throws {
        let (model, http) = try await make()
        http.json("POST", shares, #"{"shares":[\#(anna),\#(bob)]}"#)
        await model.load()
        #expect(await model.add(email: " bob@example.com ", role: .edit))
        let body = try jsonBody(try #require(http.requests("POST", shares).last))
        #expect(body["email"] as? String == "bob@example.com" && body["role"] as? String == "edit")
        #expect(model.shares.map(\.name) == ["Anna", "Bob"] && model.shares.last?.role == .edit)
    }

    @Test func rejectsAnAddressThatIsNoAddress() async throws {
        let (model, http) = try await make()
        await model.load()
        for text in ["", "bob", "bob@", "@example.com", "bob@example", "a b@example.com"] {
            #expect(await model.add(email: text, role: .view) == false)
            #expect(model.problem == .invalidEmail)
        }
        #expect(http.requests("POST", shares).isEmpty)
    }

    @Test func serverRefusalsAreShownWithTheirText() async throws {
        let (model, http) = try await make()
        http.fail("POST", shares, .notFound(body: Data(#"{"error":"User not found"}"#.utf8)))
        await model.load()
        #expect(await model.add(email: "nobody@example.com", role: .view) == false)
        #expect(model.problem == .rejected("User not found"))
        #expect(model.shares.count == 1)
        model.clearProblem()
        #expect(model.problem == nil)
    }

    @Test func removesAShare() async throws {
        let (model, http) = try await make()
        http.json("DELETE", shares, #"{"shares":[]}"#)
        await model.load()
        #expect(await model.remove(model.shares[0]))
        #expect(queryItems(try #require(http.requests("DELETE", shares).last))["shareId"] == "s1")
        #expect(model.shares.isEmpty)
    }

    @Test func publicLinkTurnsOnAndOffWithItsAddress() async throws {
        let (model, http) = try await make()
        http.json("POST", link, #"{"linkToken":"tok123"}"#)
        await model.load()
        #expect(await model.setLink(enabled: true))
        #expect(try jsonBody(try #require(http.requests("POST", link).last))["enabled"] as? Bool == true)
        #expect(model.isLinkEnabled && model.linkNeverExpires)
        #expect(model.linkURL?.absoluteString == "https://mail.example.test/d/tok123")
        http.json("POST", link, #"{"linkToken":null}"#)
        #expect(await model.setLink(enabled: false))
        #expect(!model.isLinkEnabled && model.linkURL == nil && !model.linkNeverExpires)
    }

    @Test func anExistingLinkShowsUpOnLoad() async throws {
        let (model, http) = try await make()
        http.json("GET", shares, #"{"shares":[],"linkToken":"old"}"#)
        await model.load()
        #expect(model.linkURL?.absoluteString == "https://mail.example.test/d/old")
    }

    @Test func offlineLoadIsNamedAndBlocksChanges() async throws {
        let (model, http) = try await make()
        http.fail("GET", shares, .transport(.notConnectedToInternet))
        await model.load()
        #expect(model.state == .offline)
        #expect(await model.setLink(enabled: true) == false)
        #expect(http.requests("POST", link).isEmpty)
    }

    @Test func failedChangeKeepsTheState() async throws {
        let (model, http) = try await make()
        http.fail("POST", link, .transport(.notConnectedToInternet))
        await model.load()
        #expect(await model.setLink(enabled: true) == false)
        #expect(model.problem == .failed(.offline) && !model.isLinkEnabled)
    }

    @Test func suggestsContactsFromThePrimaryMailbox() async throws {
        let (model, http) = try await make()
        http.json(
            "GET", "/api/v1/contacts/search",
            #"""
            {"contacts":[{"id":"c1","userId":null,"email":"carl@example.com","displayName":"Carl","source":"manual","blocked":false,
             "remoteContentAllowed":false,"lastSeenAt":null},
             {"id":"c2","userId":null,"email":"spam@example.com","displayName":"Spam","source":"inbound","blocked":true,
             "remoteContentAllowed":false,"lastSeenAt":null}]}
            """#)
        await model.searchContacts("ca")
        #expect(model.suggestions.map(\.email) == ["carl@example.com"])
        let query = queryItems(try #require(http.requests("GET", "/api/v1/contacts/search").last))
        #expect(query["q"] == "ca" && query["mailboxId"] == "mb1")
        await model.searchContacts("")
        #expect(model.suggestions.isEmpty)
    }

    @Test func noSuggestionsWithoutContactsAccess() async throws {
        let (session, _, http) = try await driveSession(scopes: ["jmap", "drive"])
        let item = try decodeEntry(entryJSON("f1", "Plan.pdf"))
        let model = SharingModel(session: session, item: item)
        await model.searchContacts("ca")
        #expect(model.suggestions.isEmpty)
        #expect(http.requests("GET", "/api/v1/contacts/search").isEmpty)
    }
}
