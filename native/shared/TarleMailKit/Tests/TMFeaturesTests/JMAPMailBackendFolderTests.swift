import Foundation
import Synchronization
import Testing
import TMJMAP
import TMModel
import TMNetworking
@testable import TMFeatures

/// `Mailbox/set` through the live backend, with the session and the API answered by a script.
private final class MailboxSetHTTP: HTTPClient {
    private struct Body: Decodable {
        var methodCalls: [JMAPInvocation]
    }

    private struct Envelope: Encodable {
        var methodResponses: [JMAPInvocation]
        var sessionState: String
    }

    let result: JSONValue
    let calls = Mutex<[JMAPInvocation]>([])

    init(result: JSONValue) {
        self.result = result
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if request.url.path == "/.well-known/jmap" { return HTTPResponse(status: 200, body: Data(Self.session.utf8)) }
        let invocations = try JSONDecoder().decode(Body.self, from: request.body ?? Data()).methodCalls
        calls.withLock { $0 += invocations }
        let responses = invocations.map { JMAPInvocation(name: $0.name, arguments: result, callId: $0.callId) }
        return HTTPResponse(status: 200, body: try JSONEncoder().encode(Envelope(methodResponses: responses, sessionState: "s1")))
    }

    static let session = """
        {"capabilities":{"urn:ietf:params:jmap:core":{"maxCallsInRequest":32,"maxObjectsInGet":200,"maxObjectsInSet":100},
        "urn:ietf:params:jmap:mail":{}},
        "accounts":{"usr_1":{"name":"jure@example.com","isPersonal":true,"isReadOnly":false,"accountCapabilities":{}}},
        "primaryAccounts":{"urn:ietf:params:jmap:mail":"usr_1"},
        "username":"jure@example.com","apiUrl":"https://mail.test/jmap/api",
        "downloadUrl":"https://mail.test/jmap/download/{accountId}/{blobId}/{name}?type={type}",
        "uploadUrl":"https://mail.test/jmap/upload/{accountId}",
        "eventSourceUrl":"https://mail.test/jmap/eventsource?types={types}&closeafter={closeafter}&ping={ping}",
        "state":"s1"}
        """
}

struct JMAPMailBackendFolderTests {
    private func backend(_ result: JSONValue) -> (JMAPMailBackend, MailboxSetHTTP) {
        let http = MailboxSetHTTP(result: result)
        let client = JMAPClient(serverURL: URL(string: "https://mail.test")!, credential: Credential(bearerKey: "k"), http: http)
        return (JMAPMailBackend(client: client), http)
    }

    private func set(_ fields: [String: JSONValue]) -> JSONValue {
        var object: [String: JSONValue] = ["accountId": "usr_1", "oldState": "a", "newState": "b"]
        object.merge(fields) { _, new in new }
        return .object(object)
    }

    @Test func createsAFolderBelowTheMailbox() async throws {
        let (backend, http) = backend(set(["created": ["folder": ["id": "mb1~f~new"]]]))
        let id = try await backend.createFolder(name: "Projects/2025", in: "mb1")
        #expect(id == "mb1~f~new")
        let call = try #require(http.calls.withLock { $0.first })
        #expect(call.name == "Mailbox/set")
        #expect(call.arguments["create"]?["folder"]?["name"] == "Projects/2025")
        #expect(call.arguments["create"]?["folder"]?["parentId"] == "mb1")
    }

    @Test func renamesSeveralFoldersInOneCall() async throws {
        let (backend, http) = backend(set(["updated": ["mb1~f~a": .null, "mb1~f~b": .null]]))
        try await backend.renameFolders(["mb1~f~a": "Work", "mb1~f~b": "Work/2024"])
        let calls = http.calls.withLock { $0 }
        #expect(calls.count == 1)
        #expect(calls.first?.arguments["update"]?["mb1~f~a"]?["name"] == "Work")
        #expect(calls.first?.arguments["update"]?["mb1~f~b"]?["name"] == "Work/2024")
    }

    @Test func deletingMovesTheMailToTrash() async throws {
        let (backend, http) = backend(set(["destroyed": ["mb1~f~a"]]))
        try await backend.deleteFolder(id: "mb1~f~a")
        let call = try #require(http.calls.withLock { $0.first })
        #expect(call.arguments["destroy"] == ["mb1~f~a"])
        #expect(call.arguments["onDestroyRemoveEmails"] == true)
    }

    @Test func rejectionsBecomeLoadFailures() async throws {
        let (forbidden, _) = backend(set(["notCreated": ["folder": ["type": "forbidden"]]]))
        await #expect(throws: LoadFailure.forbidden) { try await forbidden.createFolder(name: "X", in: "mb1") }

        let (missing, _) = backend(set(["notUpdated": ["mb1~f~a": ["type": "notFound"]]]))
        await #expect(throws: LoadFailure.notFound) { try await missing.renameFolders(["mb1~f~a": "X"]) }

        let (busy, _) = backend(set(["notDestroyed": ["mb1~f~a": ["type": "mailboxHasChild", "description": "Folder has children"]]]))
        await #expect(throws: LoadFailure.failed("Folder has children")) { try await busy.deleteFolder(id: "mb1~f~a") }

        let (bare, _) = backend(set(["notDestroyed": ["mb1~f~a": ["type": "mailboxHasEmail"]]]))
        await #expect(throws: LoadFailure.failed("mailboxHasEmail")) { try await bare.deleteFolder(id: "mb1~f~a") }
    }
}
