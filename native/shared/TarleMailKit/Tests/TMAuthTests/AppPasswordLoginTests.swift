import Foundation
import Testing
import TMModel
@testable import TMAuth

struct AppPasswordLoginTests {
    private func session(username: String = "me@example.com") -> Data {
        jsonData(["username": username, "accounts": [String: Any](), "apiUrl": "https://x.example/jmap/api"] as [String: Any])
    }

    @Test func bearerKeyIsValidatedAgainstTheSession() async throws {
        let server = StubServer { _ in .response(status: 200, body: session()) }
        let credential = try await AppPasswordLogin(serverURL: server.url, transport: server.transport)
            .validate(appPassword: "ep_app")
        #expect(credential == AccountCredential(
            key: "ep_app", keyId: nil, keyKind: .legacy, email: "me@example.com", scopes: ["jmap"],
            sessionURL: URL(string: "https://\(server.host)/jmap/session")!))
        let request = try #require(server.requests.first)
        #expect(request.method == "GET")
        #expect(request.path == "/jmap/session")
        #expect(request.header("Authorization") == "Bearer ep_app")
    }

    @Test func basicAuthorizationCarriesEmailAndKey() async throws {
        let server = StubServer { _ in .response(status: 200, body: session()) }
        _ = try await AppPasswordLogin(serverURL: server.url, transport: server.transport)
            .validate(appPassword: "ep_app", authorization: .basic(email: "me@example.com"))
        let expected = "Basic " + Data("me@example.com:ep_app".utf8).base64EncodedString()
        #expect(server.requests.first?.header("Authorization") == expected)
    }

    @Test func rejectedKeyAndMissingScopeAreDistinguished() async {
        let rejected = StubServer { _ in .response(status: 401, headers: ["WWW-Authenticate": "Basic realm=\"Tarle Mail JMAP\", Bearer"]) }
        await #expect(throws: AuthError.invalidCredentials) {
            try await AppPasswordLogin(serverURL: rejected.url, transport: rejected.transport).validate(appPassword: "ep_bad")
        }
        let noScope = StubServer { _ in .response(status: 403, body: jsonData(["error": "This API key does not have the jmap scope"])) }
        await #expect(throws: AuthError.missingJmapScope) {
            try await AppPasswordLogin(serverURL: noScope.url, transport: noScope.transport).validate(appPassword: "ep_other")
        }
    }

    @Test func plainHttpIsRefusedBeforeSendingTheKey() async {
        let server = StubServer { _ in .response(status: 200, body: session()) }
        await #expect(throws: AuthError.insecureServer) {
            try await AppPasswordLogin(serverURL: URL(string: "http://\(server.host)")!, transport: server.transport)
                .validate(appPassword: "ep_app")
        }
        #expect(server.requests.isEmpty)
    }

    @Test func nonJmapAnswerIsMalformed() async {
        let server = StubServer { _ in .response(status: 200, body: Data("<html>".utf8)) }
        await #expect(throws: AuthError.malformedResponse) {
            try await AppPasswordLogin(serverURL: server.url, transport: server.transport).validate(appPassword: "ep_app")
        }
    }
}
