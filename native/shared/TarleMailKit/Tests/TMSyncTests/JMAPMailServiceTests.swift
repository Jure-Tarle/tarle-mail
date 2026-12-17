import Foundation
import Synchronization
import Testing
import TMJMAP
import TMModel
import TMNetworking
@testable import TMSync

/// An `HTTPClient` that answers the session and hands each API request's calls to `handler`.
final class ScriptedHTTP: HTTPClient {
    let handler: @Sendable ([JMAPInvocation]) throws -> [JMAPInvocation]
    let requests = Mutex<[[JMAPInvocation]]>([])

    init(handler: @escaping @Sendable ([JMAPInvocation]) throws -> [JMAPInvocation]) {
        self.handler = handler
    }

    var recorded: [[JMAPInvocation]] { requests.withLock { $0 } }

    struct Body: Decodable {
        var methodCalls: [JMAPInvocation]
    }

    struct Envelope: Encodable {
        var methodResponses: [JMAPInvocation]
        var sessionState: String
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if request.url.path == "/.well-known/jmap" {
            return HTTPResponse(status: 200, body: Data(Self.session.utf8))
        }
        let calls = try JSONDecoder().decode(Body.self, from: request.body ?? Data()).methodCalls
        requests.withLock { $0.append(calls) }
        let responses = try handler(calls)
        return HTTPResponse(status: 200, body: try JSONEncoder().encode(Envelope(methodResponses: responses, sessionState: "s1")))
    }

    static let session = """
        {"capabilities":{"urn:ietf:params:jmap:core":{"maxCallsInRequest":32,"maxObjectsInGet":200,"maxObjectsInSet":100},
        "urn:ietf:params:jmap:mail":{},"urn:ietf:params:jmap:submission":{}},
        "accounts":{"usr_1":{"name":"jure@example.com","isPersonal":true,"isReadOnly":false,"accountCapabilities":{}}},
        "primaryAccounts":{"urn:ietf:params:jmap:mail":"usr_1","urn:ietf:params:jmap:submission":"usr_1"},
        "username":"jure@example.com","apiUrl":"https://mail.test/jmap/api",
        "downloadUrl":"https://mail.test/jmap/download/{accountId}/{blobId}/{name}?type={type}",
        "uploadUrl":"https://mail.test/jmap/upload/{accountId}",
        "eventSourceUrl":"https://mail.test/jmap/eventsource?types={types}&closeafter={closeafter}&ping={ping}",
        "state":"s1"}
        """
}

func service(_ handler: @escaping @Sendable ([JMAPInvocation]) throws -> [JMAPInvocation]) -> (JMAPMailService, ScriptedHTTP) {
    let http = ScriptedHTTP(handler: handler)
    let client = JMAPClient(serverURL: URL(string: "https://mail.test")!, credential: Credential(bearerKey: "k"), http: http)
    return (JMAPMailService(client: client), http)
}

func changes(_ old: String, _ new: String, created: [String] = []) -> JSONValue {
    [
        "accountId": "usr_1", "oldState": .string(old), "newState": .string(new), "hasMoreChanges": false,
        "created": .strings(created), "updated": [], "destroyed": [],
    ]
}

@Suite struct JMAPMailServiceTests {
    @Test func changesAskForEverythingInOneRequestAndMapCannotCalculateChanges() async throws {
        let (service, http) = service { calls in
            calls.map { call in
                switch call.name {
                case "Mailbox/changes": JMAPInvocation(name: call.name, arguments: changes("s1", "s2"), callId: call.callId)
                case "Email/changes": JMAPInvocation(name: "error", arguments: ["type": "cannotCalculateChanges"], callId: call.callId)
                case "Thread/changes": JMAPInvocation(name: call.name, arguments: changes("s1", "s2", created: ["t1"]), callId: call.callId)
                default: JMAPInvocation(
                    name: call.name, arguments: ["accountId": "usr_1", "state": "i", "list": [], "notFound": []], callId: call.callId)
                }
            }
        }
        let response = try await service.changes(
            ChangesRequest(mailboxSince: "s1", emailSince: "s1", threadSince: "s1", includeIdentities: true, maxChanges: 50)
        )
        #expect(http.recorded.count == 1)
        #expect(http.recorded.first?.map(\.name) == ["Mailbox/changes", "Email/changes", "Thread/changes", "Identity/get"])
        #expect(http.recorded.first?.first?.arguments["maxChanges"] == 50)
        #expect(response.email == .cannotCalculateChanges)
        #expect(response.thread == .changes(ChangeSet(oldState: "s1", newState: "s2", hasMoreChanges: false, created: ["t1"], updated: [], destroyed: [])))
        #expect(response.identities == [])
    }

    @Test func draftAndSubmissionAreSeparateRequestsWithTheRightArguments() async throws {
        let (service, http) = service { calls in
            calls.map { call in
                switch call.name {
                case "Email/set":
                    JMAPInvocation(name: call.name, arguments: ["accountId": "usr_1", "created": ["draft": ["id": "msg_d1"]]], callId: call.callId)
                default:
                    JMAPInvocation(
                        name: call.name,
                        arguments: ["accountId": "usr_1", "created": ["send": [
                            "id": "msg_s1", "identityId": "mb1~jure@example.com", "emailId": "msg_s1", "threadId": "msg_s1",
                            "undoStatus": "final",
                        ]]], callId: call.callId)
                }
            } + (calls.first?.name == "EmailSubmission/set"
                ? [JMAPInvocation(name: "Email/set", arguments: ["accountId": "usr_1", "destroyed": ["msg_d1"]], callId: calls[0].callId)] : [])
        }
        let draft = OutboxProcessor.emailDraft(
            Draft(identityId: identityId, to: [EmailAddress(email: "bob@example.com")], subject: "Hi", textBody: "Text",
                  messageId: "x@tarle.test", updatedAt: Date()),
            identity: identity)
        #expect(try await service.createDraft(draft, messageId: "x@tarle.test", destroying: []) == .created(id: "msg_d1"))
        #expect(try await service.submit(identityId: identityId, emailId: "msg_d1") == .created(id: "msg_s1"))

        let create = try #require(http.recorded.first?.first)
        #expect(create.name == "Email/set")
        #expect(create.arguments["create"]?["draft"]?["mailboxIds"] == ["mb1~drafts": true])
        #expect(create.arguments["create"]?["draft"]?["from"] == [["name": "Jure", "email": "jure@example.com"]])
        #expect(create.arguments["create"]?["draft"]?["messageId"] == ["x@tarle.test"])
        let submit = try #require(http.recorded.last?.first)
        #expect(submit.name == "EmailSubmission/set")
        #expect(submit.arguments["create"]?["send"] == ["identityId": "mb1~jure@example.com", "emailId": "msg_d1"])
    }

    @Test func rejectedSubmissionIsReported() async throws {
        let (service, _) = service { calls in
            [JMAPInvocation(
                name: "EmailSubmission/set",
                arguments: ["accountId": "usr_1", "notCreated": ["send": ["type": "forbidden", "description": "read only"]]],
                callId: calls[0].callId)]
        }
        #expect(
            try await service.submit(identityId: identityId, emailId: "d")
                == .rejected(SetRejection(type: "forbidden", description: "read only")))
    }

    @Test func sendLookupChecksDraftMessageIdAndSubmissionsInOneRequest() async throws {
        let (service, http) = service { calls in
            calls.map { call in
                switch call.name {
                case "Email/query", "EmailSubmission/query":
                    JMAPInvocation(
                        name: call.name,
                        arguments: ["accountId": "usr_1", "queryState": "q", "canCalculateChanges": false, "position": 0, "ids": []],
                        callId: call.callId)
                case "Email/get" where call.arguments["ids"] != nil:
                    JMAPInvocation(name: call.name, arguments: ["accountId": "usr_1", "state": "s", "list": [], "notFound": ["msg_d1"]], callId: call.callId)
                default:
                    JMAPInvocation(name: call.name, arguments: ["accountId": "usr_1", "state": "s", "list": [], "notFound": []], callId: call.callId)
                }
            }
        }
        let lookup = try await service.lookupSend(messageId: "x@tarle.test", draftEmailId: "msg_d1")
        #expect(lookup == SendLookup(draftExists: false, messages: [], submittedEmailIds: []))
        let calls = try #require(http.recorded.first)
        #expect(http.recorded.count == 1)
        #expect(calls.map(\.name) == ["Email/get", "Email/query", "Email/get", "EmailSubmission/query", "EmailSubmission/get"])
        #expect(calls[1].arguments["filter"] == ["header": ["Message-ID", "x@tarle.test"]])
    }

    @Test func bracketedMessageIdIsSentAndQueriedWithoutBrackets() async throws {
        #expect(JMAPMailService.bare("<x@tarle.test>") == "x@tarle.test")
        #expect(JMAPMailService.bare("x@tarle.test") == "x@tarle.test")
        let (service, http) = service { calls in
            calls.map { call in
                switch call.name {
                case "Email/set":
                    JMAPInvocation(name: call.name, arguments: ["accountId": "usr_1", "created": ["draft": ["id": "msg_d1"]]], callId: call.callId)
                case "Email/query", "EmailSubmission/query":
                    JMAPInvocation(
                        name: call.name,
                        arguments: ["accountId": "usr_1", "queryState": "q", "canCalculateChanges": false, "position": 0, "ids": []],
                        callId: call.callId)
                default:
                    JMAPInvocation(name: call.name, arguments: ["accountId": "usr_1", "state": "s", "list": [], "notFound": []], callId: call.callId)
                }
            }
        }
        let draft = EmailDraft(mailbox: .role(mailboxId: "mb1", role: .drafts), from: EmailAddress(email: "jure@example.com"))
        _ = try await service.createDraft(draft, messageId: "<x@tarle.test>", destroying: [])
        _ = try await service.lookupSend(messageId: "<x@tarle.test>", draftEmailId: nil)
        let create = try #require(http.recorded.first?.first)
        #expect(create.arguments["create"]?["draft"]?["messageId"] == ["x@tarle.test"])
        let query = try #require(http.recorded.last?.first(where: { $0.name == "Email/query" }))
        #expect(query.arguments["filter"] == ["header": ["Message-ID", "x@tarle.test"]])
    }

    @Test func unauthorizedMapsToAuthFailure() async throws {
        let (service, _) = service { _ in throw HTTPError.unauthorized(body: Data()) }
        do {
            _ = try await service.snapshot()
            Issue.record("expected an error")
        } catch {
            #expect(SyncFailure(error) == .unauthorized)
        }
    }

    @Test func topPagesAreOneQueryPerMailbox() async throws {
        let (service, http) = service { calls in
            calls.map { call in
                JMAPInvocation(
                    name: call.name,
                    arguments: ["accountId": "usr_1", "queryState": "q", "canCalculateChanges": false, "position": 0,
                                "ids": .strings([call.arguments["filter"]?["inMailbox"]?.stringValue ?? ""])],
                    callId: call.callId)
            }
        }
        let ids = try await service.queryEmailIds([
            EmailListQuery(mailboxId: inbox, limit: 100), EmailListQuery(mailboxId: sent, anchor: "e9", anchorOffset: 1, limit: 100),
        ])
        #expect(ids == [[inbox], [sent]])
        let calls = try #require(http.recorded.first)
        #expect(calls[0].arguments["sort"] == [["property": "receivedAt", "isAscending": false]])
        #expect(calls[1].arguments["anchor"] == "e9")
        #expect(calls[1].arguments["position"] == nil)
    }
}
