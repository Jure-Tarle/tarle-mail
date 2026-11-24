import Foundation
import Testing
import TMModel
import TMNetworking
@testable import TMJMAP

/// The JMAP methods the sync engine and the actions rely on beyond the read paths of `ContractJMAPTests`: threads,
/// change feeds, keyword and folder writes, search snippets and the answers for a key the server does not know
/// (plans/03 S11). Writes restore what they change.
@Suite(.serialized, .enabled(if: ContractEnvironment.isConfigured, ContractEnvironment.skipMessage))
struct ContractJMAPWriteTests {
    private let environment: ContractEnvironment
    private let client: JMAPClient
    private let userMailbox: String

    init() async throws {
        environment = try ContractEnvironment.required()
        client = try await ContractSignIn.shared.client(environment: environment)
        userMailbox = try environment.value("TM_USER_MAILBOX_ID")
    }

    // MARK: Threads and change feeds

    @Test func threadGetListsTheMessagesOfAThread() async throws {
        let filter = EmailFilter.condition(EmailFilterCondition(inMailbox: .account(mailboxId: userMailbox)))
        let (_, emails) = try await client.queryAndGetEmails(filter: filter, limit: 50)
        let threadIds = Set(try emails.compactMap { try $0.summary().threadId })
        #expect(!threadIds.isEmpty)
        let threads = try await client.call(ThreadGet(ids: .list(Array(threadIds))))
        #expect(threads.list.count == threadIds.count && threads.notFound.isEmpty)
        #expect(threads.list.contains { $0.emailIds.count >= 3 })  // the fixture has threads of 3 to 5 messages
        let unknown = try await client.call(ThreadGet(ids: .list(["nfx-no-thread"])))
        #expect(unknown.notFound == ["nfx-no-thread"])
    }

    @Test func mailboxAndEmailChangesFromTheCurrentStateAreEmpty() async throws {
        let mailboxes = try await client.call(MailboxGet(ids: .list([userMailbox])))
        let changes = try await client.call(MailboxChanges(sinceState: mailboxes.state))
        #expect(changes.created.isEmpty && changes.updated.isEmpty && changes.destroyed.isEmpty && !changes.hasMoreChanges)
        #expect(changes.newState == mailboxes.state)

        let emails = try await client.call(EmailGet(ids: .list(["nfx-msg-0500"]), properties: ["id"]))
        let emailChanges = try await client.call(EmailChanges(sinceState: emails.state))
        #expect(emailChanges.created.isEmpty && emailChanges.destroyed.isEmpty)
        #expect(emailChanges.oldState == emails.state)
    }

    // MARK: Writes

    @Test func aKeywordIsSetAndClearedOnAMessage() async throws {
        let id = "nfx-msg-0499"
        let before = try await client.call(EmailGet(ids: .list([id]), properties: ["id", "keywords"]))
        let beforeEmail = try #require(before.list.first)
        let had = (beforeEmail.keywords ?? [:])[Keyword.flagged.rawValue] == true

        let flagged = try await client.call(EmailSet(update: [id: EmailPatch().settingKeyword(.flagged, to: !had)]))
        #expect(flagged.notUpdated.isEmpty && flagged.updated.keys.contains(id))
        let after = try await client.call(EmailGet(ids: .list([id]), properties: ["id", "keywords"]))
        let afterEmail = try #require(after.list.first)
        #expect(((afterEmail.keywords ?? [:])[Keyword.flagged.rawValue] == true) == !had)
        #expect(after.state != before.state)

        let restored = try await client.call(EmailSet(update: [id: EmailPatch().settingKeyword(.flagged, to: had)]))
        #expect(restored.notUpdated.isEmpty)
    }

    @Test func aMessageMovesToAFolderAndBack() async throws {
        let id = "nfx-msg-0498"
        let before = try await client.call(EmailGet(ids: .list([id]), properties: ["id", "mailboxIds"]))
        let beforeEmail = try #require(before.list.first)
        let origin = try #require(beforeEmail.mailboxIds?.keys.first)
        let target = MailboxRef.role(mailboxId: userMailbox, role: .archive)
        guard origin != target.encoded else { return }  // already there; the fixture spreads inbox mail over the folders

        let moved = try await client.call(EmailSet(update: [id: EmailPatch().moving(to: target)]))
        #expect(moved.notUpdated.isEmpty)
        let inArchive = try await client.call(EmailGet(ids: .list([id]), properties: ["id", "mailboxIds"]))
        let archived = try #require(inArchive.list.first)
        #expect(archived.mailboxIds == [target.encoded: true])
        let back = try #require(MailboxRef(encoded: origin))
        _ = try await client.call(EmailSet(update: [id: EmailPatch().moving(to: back)]))
        let restored = try await client.call(EmailGet(ids: .list([id]), properties: ["id", "mailboxIds"]))
        let home = try #require(restored.list.first)
        #expect(home.mailboxIds == [origin: true])
    }

    @Test func aFolderIsCreatedRenamedAndDestroyed() async throws {
        let name = "Contract \(UUID().uuidString.prefix(8))"
        let created = try await client.call(
            MailboxSet(create: ["new": MailboxCreate(name: name, parentId: .account(mailboxId: userMailbox))]))
        let id = try #require(created.created["new"]?.id, "created: \(created.created), notCreated: \(created.notCreated)")
        #expect(MailboxRef(encoded: id) == .folder(mailboxId: userMailbox, folderId: String(id.split(separator: "~").last ?? "")))

        let renamed = try await client.call(MailboxSet(rename: [id: name + " renamed"]))
        #expect(renamed.notUpdated.isEmpty)
        let listed = try await client.call(MailboxGet(ids: .list([id]))).list
        #expect(listed.first?.name == name + " renamed")

        let destroyed = try await client.call(MailboxSet(destroy: [id]))
        #expect(destroyed.destroyed == [id] && destroyed.notDestroyed.isEmpty)
        #expect(try await client.call(MailboxGet(ids: .list([id]))).notFound == [id])
    }

    @Test func writesToUnknownObjectsAreReportedPerObject() async throws {
        let update = try await client.call(EmailSet(update: ["nfx-does-not-exist": EmailPatch().settingKeyword(.seen, to: true)]))
        #expect(update.notUpdated["nfx-does-not-exist"]?.type == "notFound")
        let folder = try await client.call(MailboxSet(rename: ["nfx-does-not-exist": "x"]))
        #expect(folder.notUpdated["nfx-does-not-exist"] != nil)
        let destroy = try await client.call(MailboxSet(destroy: ["nfx-does-not-exist"]))
        #expect(destroy.notDestroyed["nfx-does-not-exist"] != nil)
    }

    @Test func aSharedMailboxWithReadOnlyAccessRefusesWrites() async throws {
        let readOnly = try environment.value("TM_SHARED_READ_ONLY_ID")
        let filter = EmailFilter.condition(EmailFilterCondition(inMailbox: .role(mailboxId: readOnly, role: .inbox)))
        let query = try await client.call(EmailQuery(filter: filter, limit: 1))
        let id = try #require(query.ids.first)
        let result = try await client.call(EmailSet(update: [id: EmailPatch().settingKeyword(.flagged, to: true)]))
        #expect(result.updated.isEmpty)
        #expect(result.notUpdated[id] != nil)
    }

    // MARK: Search

    @Test func aTextQueryFindsMessagesAndSnippetsHighlightTheMatch() async throws {
        // A word of a real subject, so the test does not depend on the generator's wording.
        let mailbox = EmailFilter.condition(EmailFilterCondition(inMailbox: .account(mailboxId: userMailbox)))
        let (_, emails) = try await client.queryAndGetEmails(filter: mailbox, limit: 5)
        let subject = try #require(try emails.first?.summary().subject)
        let word = try #require(subject.split(separator: " ").map(String.init).max { $0.count < $1.count })
        let filter = EmailFilter.condition(EmailFilterCondition(inMailbox: .account(mailboxId: userMailbox), text: word))
        let query = try await client.call(EmailQuery(filter: filter, sort: [.receivedAt()], limit: 5, calculateTotal: true))
        #expect(!query.ids.isEmpty && (query.total ?? 0) > 0, "no hit for \"\(word)\" from \"\(subject)\"")
        let snippets = try await client.call(SearchSnippetGet(filter: filter, emailIds: .list(query.ids)))
        #expect(snippets.list.count + snippets.notFound.count == query.ids.count)
        let none = try await client.call(
            EmailQuery(filter: .condition(EmailFilterCondition(inMailbox: .account(mailboxId: userMailbox), text: "zzqxnomatchzz")), limit: 5))
        #expect(none.ids.isEmpty)
    }

    // MARK: Key problems

    @Test func anUnknownKeyIsUnauthorized() async throws {
        let server = try environment.serverURL()
        let stranger = JMAPClient(
            serverURL: server, credential: Credential(bearerKey: "ep_contract_unknown_key_0000000000000000"),
            http: URLSessionHTTPClient(retryPolicy: RetryPolicy(maxRetries: 0)))
        await #expect {
            _ = try await stranger.session()
        } throws: { error in
            if case JMAPError.http(.unauthorized) = error { return true }
            return false
        }
        await #expect {
            _ = try await stranger.call(MailboxGet())
        } throws: { error in
            if case JMAPError.http(.unauthorized) = error { return true }
            return false
        }
    }

    @Test func aMalformedRequestIsAProblemDetail() async throws {
        let server = try environment.serverURL()
        let key = try await ContractSignIn.shared.key(environment: environment)
        var request = URLRequest(url: server.appending(path: "jmap"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{".utf8)
        let (_, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        #expect((400..<500).contains(status), "malformed JMAP body: \(status)")
    }
}
