import Foundation
import Testing
import TMModel
import TMNetworking
@testable import TMJMAP

/// JMAP contract against the B11 fixtures of a local Tarle Mail server (plans/03 section 6, plans/01 M0.2).
@Suite(.enabled(if: ContractEnvironment.isConfigured, ContractEnvironment.skipMessage))
struct ContractJMAPTests {
    private let environment: ContractEnvironment
    private let client: JMAPClient
    private let userMailbox: String

    init() async throws {
        environment = try ContractEnvironment.required()
        client = try await ContractSignIn.shared.client(environment: environment)
        userMailbox = try environment.value("TM_USER_MAILBOX_ID")
    }

    // MARK: Session

    @Test func sessionDescribesTheMailAccountAndLimits() async throws {
        let session = try await client.session()
        #expect(session.username == (try environment.value("TM_USER_EMAIL")))
        #expect(session.capabilities.keys.contains(JMAPCapability.core))
        #expect(session.capabilities.keys.contains(JMAPCapability.mail))
        #expect(session.capabilities.keys.contains(JMAPCapability.submission))
        let accountId = try session.mailAccountID()
        #expect(session.accounts[accountId]?.isPersonal == true)
        #expect(session.limits.maxCallsInRequest == 32)
        #expect(session.limits.maxObjectsInGet == 200)
        #expect(session.limits.maxSizeUpload == 10 * 1024 * 1024)
        #expect(!session.state.isEmpty)
        _ = try session.uploadURL(accountId: accountId)
        _ = try session.eventSourceURL(types: ["*"], pingSeconds: 30)
    }

    // MARK: Mailbox/get

    @Test func mailboxGetListsTheRoleMailboxesFoldersAndSharedMailboxes() async throws {
        let mailboxes = try await client.call(MailboxGet()).list
        let byId = Dictionary(uniqueKeysWithValues: mailboxes.map { ($0.id, $0) })

        let root = try #require(byId[userMailbox])
        #expect(root.role == nil && root.parentId == nil)
        for role in SystemRole.allCases {
            let mailbox = try #require(byId[MailboxRef.role(mailboxId: userMailbox, role: role).encoded], "role \(role)")
            #expect(mailbox.role == role)
            #expect(mailbox.parentId == userMailbox)
            #expect(mailbox.myRights.mayReadItems)
        }
        let folders = mailboxes.filter { $0.parentId == userMailbox && $0.role == nil }
        #expect(Set(folders.map(\.name)) == ["Projects", "Projects/Alpha", "Projects/Beta", "Receipts", "Receipts/2026", "Travel"])

        for key in ["READ_ONLY", "SEND_ON_BEHALF", "SEND_AS", "FULL_ACCESS"] {
            let id = try environment.value("TM_SHARED_\(key)_ID")
            let shared = try #require(byId[id], "shared mailbox \(id)")
            #expect(shared.myRights.mayReadItems)
            // Only the read-only grant may neither submit nor change mail.
            #expect(shared.myRights.maySubmit == (key != "READ_ONLY"))
            #expect(shared.myRights.mayAddItems == (key != "READ_ONLY"))
            #expect(byId["\(id)~inbox"]?.role == .inbox)
        }
    }

    @Test func mailboxGetByIdsReturnsOnlyThoseAndReportsUnknownOnes() async throws {
        let inbox = MailboxRef.role(mailboxId: userMailbox, role: .inbox).encoded
        let result = try await client.call(MailboxGet(ids: .list([inbox, "nfx-does-not-exist"])))
        #expect(result.list.map(\.id) == [inbox])
        #expect(result.notFound == ["nfx-does-not-exist"])
    }

    // MARK: Email/query and Email/get

    @Test func emailQueryTotalCoversTheBulkMailbox() async throws {
        let filter = EmailFilter.condition(EmailFilterCondition(inMailbox: .account(mailboxId: userMailbox)))
        let query = try await client.call(EmailQuery(filter: filter, sort: [.receivedAt()], limit: 50, calculateTotal: true))
        let total = try #require(query.total, "Email/query must report total when asked")
        let (_, emails) = try await client.queryAndGetEmails(filter: filter, limit: 50)
        let expected = try #require(Int(environment.value("TM_BULK_MESSAGE_COUNT")))
        #expect(total >= expected)
        #expect(emails.count == 50)
        for email in emails { _ = try email.summary() }

        let root = try #require(try await client.call(MailboxGet(ids: .list([userMailbox]))).list.first)
        #expect(root.totalEmails == total)

        // The root mailbox also lists the two templates and the scheduled send next to the 500 generated messages.
        withKnownIssue("Email/query on the account mailbox counts templates and the scheduled send: total \(total), not \(expected)") {
            #expect(total == expected)
        }
    }

    @Test func queryingAllBulkMessagesPagesAcrossTheLimits() async throws {
        let filter = EmailFilter.condition(EmailFilterCondition(inMailbox: .account(mailboxId: userMailbox)))
        let query = try await client.call(EmailQuery(filter: filter, sort: [.receivedAt()], limit: 600, calculateTotal: true))
        let total = try #require(query.total)
        #expect(query.ids.count == min(600, total))
        #expect(Set(query.ids).count == query.ids.count)
        #expect(query.ids.contains("nfx-msg-0001") && query.ids.contains("nfx-msg-0500"))

        // Email/get of more ids than maxObjectsInGet is split by the client and comes back whole.
        let emails = try await client.call(EmailGet(ids: .list(Array(query.ids.prefix(450))), properties: EmailProperties.summary))
        #expect(emails.list.count == 450)
        #expect(emails.notFound.isEmpty)
    }

    @Test func emailGetReturnsTheDetailOfOneMessage() async throws {
        let emails = try await client.call(
            EmailGet(ids: .list(["nfx-msg-0500"]), properties: EmailProperties.detail, fetchTextBodyValues: true, fetchHTMLBodyValues: true))
        let email = try #require(emails.list.first)
        #expect(email.id == "nfx-msg-0500")
        let detail = try email.detail()
        #expect(detail.summary.id == "nfx-msg-0500")
        #expect(detail.textBody != nil || detail.htmlBody != nil)
    }

    @Test func emailQueryChangesIsNotSupported() async throws {
        let error = await #expect(throws: JMAPError.self) {
            try await client.call(EmailQueryChanges(sinceQueryState: "c1:0:0"))
        }
        #expect(error?.isCannotCalculateChanges == true)
    }

    // MARK: Identities

    @Test func identityGetListsTheAddressesOfEveryMailboxThatMaySubmit() async throws {
        let identities = try await client.call(IdentityGet()).list
        let emails = Set(identities.map(\.email))
        #expect(emails.contains(try environment.value("TM_USER_EMAIL")))
        #expect(emails.contains("user.alias@native.test"))
        for identity in identities { #expect(identity.id.address == identity.email) }

        let mailboxesWithIdentity = Set(identities.map(\.id.mailboxId))
        #expect(mailboxesWithIdentity.contains(userMailbox))
        for key in ["SEND_ON_BEHALF", "SEND_AS", "FULL_ACCESS"] {
            let id = try environment.value("TM_SHARED_\(key)_ID")
            #expect(mailboxesWithIdentity.contains(id), "identity for \(id)")
        }
        // A read-only grant cannot submit, so it has no identity.
        #expect(!mailboxesWithIdentity.contains(try environment.value("TM_SHARED_READ_ONLY_ID")))
    }

    @Test func identityChangesIsCannotCalculateChanges() async throws {
        let error = await #expect(throws: JMAPError.self) {
            try await client.call(IdentityChanges(sinceState: "identities"))
        }
        #expect(error?.isCannotCalculateChanges == true)
    }

    // MARK: Blobs

    @Test func smallBlobUploadReturnsABlobRefAndDownloadsAgain() async throws {
        let payload = Data("hello contract \(UUID().uuidString)".utf8)
        let uploaded = try await client.upload(payload, type: "text/plain", name: "contract.txt")
        #expect(uploaded.size == payload.count)
        #expect(uploaded.type == "text/plain")
        #expect(uploaded.blobId.kind == .upload)

        let destination = FileManager.default.temporaryDirectory.appending(path: "contract-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: destination) }
        try await client.download(blob: uploaded.blobId, name: "contract.txt", type: "text/plain", to: destination)
        #expect(try Data(contentsOf: destination) == payload)
    }

    // MARK: EventSource

    /// The server sends the current state right after the connection opens, so this ends in a second or two;
    /// the 40 s bound covers a server that only answers with its first ping.
    @Test(.timeLimit(.minutes(3))) func eventSourceDeliversTheCurrentState() async throws {
        let accountId = try await client.session().mailAccountID()
        let change = await withTaskGroup(of: StateChange?.self) { group in
            group.addTask {
                var iterator = self.client.stateChanges(types: ["*"], pingSeconds: 30, backoff: .none).makeAsyncIterator()
                return await iterator.next()
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(40))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        let states = try #require(change?.states(for: accountId), "no state event within 40 s")
        #expect(states["Mailbox"] != nil)
        #expect(states["Email"] != nil)
    }
}
