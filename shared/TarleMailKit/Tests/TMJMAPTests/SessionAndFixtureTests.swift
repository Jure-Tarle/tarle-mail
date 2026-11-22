import Foundation
import Testing
import TMModel
import TMNetworking
@testable import TMJMAP

/// AC1: fixtures modelled on the server's responses are read without errors and map to TMModel.
@Suite struct SessionAndFixtureTests {
    @Test func sessionFollowsWellKnownRedirectAndDecodes() async throws {
        let fake = FakeJMAPServer()
        let session = try await fake.client().session()

        #expect(session.apiUrl.absoluteString == "https://\(fake.host)/jmap/api")
        #expect(session.state == "c1:1:0123456789abcdef")
        #expect(session.username == "jure@example.com")
        #expect(try session.mailAccountID() == "usr_1")
        #expect(session.primaryAccounts[JMAPCapability.submission] == "usr_1")
        #expect(session.accounts["usr_1"]?.isReadOnly == false)
        #expect(session.limits == JMAPLimits(maxCallsInRequest: 32, maxObjectsInGet: 200, maxObjectsInSet: 100, maxQueryLimit: 250))
        let paths = fake.requests.map(\.url.path)
        #expect(paths == ["/.well-known/jmap", "/jmap/session"])
        #expect(fake.requests.allSatisfy { $0.headers["Authorization"] == "Bearer key-1" })
    }

    @Test func sessionIsCachedAndRefetchedWhenSessionStateChanges() async throws {
        let fake = FakeJMAPServer(api: { calls, _ in
            calls.map { Fixtures.invocation("Core/echo", "{}", $0.callId) }
        })
        let client = fake.client()
        _ = try await client.session()
        _ = try await client.session()
        #expect(fake.sessionFetches.withLock { $0 } == 1)

        // Same sessionState in the response: the cache stays.
        var builder = JMAPRequestBuilder()
        _ = builder.add(MailboxGet())
        _ = try await client.execute(builder)
        #expect(fake.sessionFetches.withLock { $0 } == 1)

        // The server moved on: the next call fetches the session again.
        fake.sessionState.withLock { $0 = "c1:2:0123456789abcdef" }
        _ = try await client.execute(builder)
        _ = try await client.session()
        #expect(fake.sessionFetches.withLock { $0 } == 2)
        #expect(try await client.session().state == "c1:2:0123456789abcdef")
    }

    @Test func sessionOnAnotherOriginIsRejected() async throws {
        let host = "t\(UUID().uuidString.prefix(8).lowercased()).test"
        let bad = Fixtures.session(origin: "https://evil.example", state: "s")
        _ = StubURLProtocol.register(host: host) { _ in .json(bad) }
        let configuration = URLSessionHTTPClient.makeConfiguration()
        configuration.protocolClasses = [StubURLProtocol.self]
        let client = JMAPClient(
            serverURL: URL(string: "https://\(host)")!, credential: Credential(bearerKey: "k"),
            http: URLSessionHTTPClient(configuration: configuration), transferConfiguration: configuration
        )
        await #expect(throws: JMAPError.self) { try await client.session() }
    }

    @Test func plainHttpServerIsRefusedByTransport() async throws {
        let fake = FakeJMAPServer()
        let client = fake.client(serverURL: URL(string: "http://\(fake.host)")!)
        await #expect(throws: JMAPError.http(.insecureTransport)) { try await client.session() }
        #expect(fake.requests.isEmpty)
    }

    @Test func unauthorizedIsAnHTTPError() async throws {
        let fake = FakeJMAPServer(extraRoutes: { _ in .json(#"{"error":"Unauthorized"}"#, status: 401) })
        await #expect(throws: JMAPError.http(.unauthorized(body: Data(#"{"error":"Unauthorized"}"#.utf8)))) { try await fake.client().session() }
    }

    @Test func mailboxGetDecodesToTMModel() async throws {
        let fake = FakeJMAPServer(api: { calls, _ in [Fixtures.invocation("Mailbox/get", Fixtures.mailboxGet, calls[0].callId)] })
        let response = try await fake.client().call(MailboxGet())

        #expect(response.accountId == "usr_1")
        #expect(response.state == "c1:42:0123456789abcdef")
        #expect(response.list.map(\.id) == ["mb1", "mb1~inbox", "mb1~f~fld_7"])
        let inbox = response.list[1]
        #expect(inbox.role == .inbox)
        #expect(inbox.parentId == "mb1")
        #expect(inbox.unreadEmails == 3)
        #expect(inbox.myRights.maySubmit)
        #expect(response.list[0].role == nil)
        #expect(response.list[2].myRights.mayRename)
        #expect(MailboxRef(encoded: response.list[2].id) == .folder(mailboxId: "mb1", folderId: "fld_7"))
        let call = fake.apiCalls[0][0]
        #expect(call.name == "Mailbox/get")
        #expect(call.arguments["accountId"] == "usr_1")
        #expect(call.arguments["ids"] == nil)
    }

    @Test func emailGetWithBodiesMapsToSummaryAndDetail() async throws {
        let fake = FakeJMAPServer(api: { calls, _ in [Fixtures.invocation("Email/get", Fixtures.emailGetWithBodies, calls[0].callId)] })
        let response = try await fake.client().call(
            EmailGet(
                ids: .list(["msg_1", "msg_2", "msg_gone"]), properties: EmailProperties.detail + ["header:message-id"],
                fetchTextBodyValues: true, fetchHTMLBodyValues: true
            )
        )
        #expect(response.notFound == ["msg_gone"])
        #expect(response.list.count == 2)

        let args = fake.apiCalls[0][0].arguments
        #expect(args["fetchTextBodyValues"] == true)
        #expect(args["fetchHTMLBodyValues"] == true)
        #expect(args["ids"] == ["msg_1", "msg_2", "msg_gone"])

        let detail = try response.list[0].detail()
        #expect(detail.id == "msg_1")
        #expect(detail.summary.threadId == "thr_1")
        #expect(detail.summary.mailboxIds == ["mb1~inbox"])
        #expect(detail.summary.keywords == [.seen, .flagged])
        #expect(detail.summary.from == [EmailAddress(name: "Anna Müller", email: "anna@example.org")])
        #expect(detail.summary.to == [EmailAddress(name: nil, email: "jure@example.com")])
        #expect(detail.summary.subject == "Angebot Überarbeitung")
        #expect(detail.summary.hasAttachment)
        #expect(detail.summary.size == 2310)
        #expect(detail.summary.preview == "Hallo Jure, anbei das Angebot")
        // Milliseconds are kept.
        #expect(abs(detail.summary.receivedAt.timeIntervalSince1970 - 1_795_166_130.123) < 0.0005)
        #expect(detail.cc == [EmailAddress(name: "Bob", email: "bob@example.org")])
        #expect(detail.messageId == ["abc123@mail.example.org"])
        #expect(detail.references == ["root1@example.com", "prev42@example.com"])
        #expect(detail.textBody == "Hallo Jure,\nanbei das Angebot.")
        #expect(detail.htmlBody == "<p>Hallo Jure,</p><p>anbei das <b>Angebot</b>.</p>")
        #expect(detail.attachments.count == 2)
        #expect(detail.attachments[0] == Attachment(blobId: BlobRef(kind: .attachment, id: "att_9"), name: "angebot.pdf", type: "application/pdf", size: 1500))
        #expect(detail.attachments[1].isInline)
        #expect(detail.attachments[1].cid == "logo@x")
        // Only string headers become EmailHeader; the address form does not.
        #expect(detail.headers == [EmailHeader(name: "message-id", value: "<abc123@mail.example.org>"), EmailHeader(name: "subject", value: "Angebot Überarbeitung")])

        // A draft without recipients and subject, whose textBody and htmlBody are the same plain part.
        let draft = try response.list[1].detail()
        #expect(draft.summary.subject == nil)
        #expect(draft.summary.to == [])
        #expect(draft.summary.keywords == [.seen, .draft])
        #expect(draft.messageId == [])
        #expect(draft.textBody == "Entwurf")
        #expect(draft.htmlBody == nil)
    }

    @Test func emailMappingReportsMissingAndMalformedProperties() throws {
        let missing = try JSONValue.object(["id": "m1"]).decode(JMAPEmail.self)
        #expect(throws: JMAPError.self) { try missing.summary() }

        let badMailbox = try JSONValue.object([
            "id": "m1", "threadId": "t1", "mailboxIds": ["no/such~id~x~y": true], "receivedAt": "2026-11-20T09:15:30Z",
        ]).decode(JMAPEmail.self)
        #expect(throws: JMAPError.self) { try badMailbox.summary() }

        // Seconds without a fraction are fine, too.
        let plain = try JSONValue.object([
            "id": "m1", "threadId": "t1", "mailboxIds": ["mb1~f~x": true], "receivedAt": "2026-11-20T09:15:30Z",
        ]).decode(JMAPEmail.self)
        #expect(try plain.summary().receivedAt == Date(timeIntervalSince1970: 1_795_166_130))
    }

    @Test func emailQueryDecodes() async throws {
        let fake = FakeJMAPServer(api: { calls, _ in [Fixtures.invocation("Email/query", Fixtures.emailQuery, calls[0].callId)] })
        let response = try await fake.client().call(
            EmailQuery(filter: .condition(EmailFilterCondition(inMailbox: .role(mailboxId: "mb1", role: .inbox))), limit: 50, calculateTotal: true)
        )
        #expect(response.ids == ["msg_1", "msg_2", "msg_3"])
        #expect(response.total == 3)
        #expect(response.canCalculateChanges == false)
        #expect(response.queryState == "c1:42:0123456789abcdef")
        #expect(response.position == 0)
    }

    @Test func identityGetDecodesToTMModel() async throws {
        let fake = FakeJMAPServer(api: { calls, _ in [Fixtures.invocation("Identity/get", Fixtures.identityGet, calls[0].callId)] })
        let response = try await fake.client().call(IdentityGet())

        #expect(response.state == "identities")
        #expect(response.list.count == 2)
        let first = response.list[0]
        #expect(first.id == IdentityID(mailboxId: "mb1", address: "jure@example.com"))
        #expect(first.name == "Jure Tarle")
        #expect(first.replyTo == nil)
        #expect(first.mayDelete == false)
        // Identity/get needs the submission capability.
        #expect(fake.apiRequests.count == 1)
        let using = try JSONDecoder().decode(DecodedRequest.self, from: fake.apiRequests[0].body).using
        #expect(using == [JMAPCapability.core, JMAPCapability.submission])
    }

    @Test func queryAndGetEmailsRunsOneRequestWithBackReference() async throws {
        let fake = FakeJMAPServer(api: { calls, _ in
            [
                Fixtures.invocation("Email/query", Fixtures.emailQuery, calls[0].callId),
                Fixtures.invocation("Email/get", Fixtures.emailGetWithBodies, calls[1].callId),
            ]
        })
        let result = try await fake.client().queryAndGetEmails(limit: 500)
        #expect(result.query.ids.count == 3)
        #expect(result.emails.count == 2)
        let calls = fake.apiCalls
        #expect(calls.count == 1)
        // The query is capped at maxObjectsInGet so the referenced get cannot exceed it.
        #expect(calls[0][0].arguments["limit"] == 200)
        #expect(calls[0][1].arguments["#ids"] == ["resultOf": "c1", "name": "Email/query", "path": "/ids"])
        #expect(calls[0][1].arguments["ids"] == nil)
    }
}
