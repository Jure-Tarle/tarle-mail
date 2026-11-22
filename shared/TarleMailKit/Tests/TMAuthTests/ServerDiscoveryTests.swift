import Foundation
import Testing
@testable import TMAuth

struct ServerDiscoveryTests {
    private static let tarleChallenge = ["WWW-Authenticate": #"Basic realm="Tarle Mail JMAP", Bearer"#]

    private func discover(_ result: StubResult, input: String? = nil) async throws -> (ServerDiscoveryResult, StubServer) {
        let server = StubServer { _ in result }
        let outcome = try await ServerDiscovery(transport: server.transport).discover(input ?? server.host)
        return (outcome, server)
    }

    // MARK: AC3 probe

    @Test func redirectToJmapSessionIsTarleMail() async throws {
        let (outcome, server) = try await discover(.redirect(location: "/jmap/session"))
        #expect(outcome == .tarleMailServer(server.url))
        let request = try #require(server.requests.first)
        #expect(request.path == "/.well-known/jmap")
        #expect(request.header("Authorization") == nil)
        #expect(server.requests.count == 1)
    }

    @Test func absoluteRedirectOnSameHostIsTarleMail() async throws {
        let server = StubServer { request in .redirect(location: "https://\(request.request.url!.host()!)/jmap/session") }
        let outcome = try await ServerDiscovery(transport: server.transport).discover(server.host)
        #expect(outcome == .tarleMailServer(server.url))
    }

    @Test func unauthorizedWithTarleChallengeIsTarleMail() async throws {
        let (outcome, server) = try await discover(.response(status: 401, headers: Self.tarleChallenge))
        #expect(outcome == .tarleMailServer(server.url))
    }

    @Test func unauthorizedWithOtherChallengeIsNotTarleMail() async throws {
        let (outcome, _) = try await discover(.response(status: 401, headers: ["WWW-Authenticate": #"Basic realm="Other""#]))
        #expect(outcome == .notTarleMail)
    }

    @Test func htmlPageIsNotTarleMail() async throws {
        let (outcome, _) = try await discover(.response(
            status: 200, headers: ["Content-Type": "text/html"], body: Data("<html></html>".utf8)))
        #expect(outcome == .notTarleMail)
    }

    @Test func redirectElsewhereIsNotTarleMail() async throws {
        let (other, _) = try await discover(.redirect(location: "https://other.example/jmap/session"))
        #expect(other == .notTarleMail)
        let (path, _) = try await discover(.redirect(location: "/login"))
        #expect(path == .notTarleMail)
    }

    @Test func notFoundIsNotTarleMail() async throws {
        let (outcome, _) = try await discover(.response(status: 404))
        #expect(outcome == .notTarleMail)
    }

    @Test func connectionFailureIsUnreachable() async throws {
        let (outcome, _) = try await discover(.failure(.cannotConnectToHost))
        #expect(outcome == .unreachable(.cannotConnectToHost))
    }

    // MARK: AC3 https rule

    @Test func plainHttpOnNonLoopbackIsRejectedWithoutRequest() async {
        let server = StubServer { _ in .response(status: 401, headers: Self.tarleChallenge) }
        await #expect(throws: AuthError.insecureServer) {
            try await ServerDiscovery(transport: server.transport).discover("http://\(server.host)")
        }
        #expect(server.requests.isEmpty)
    }

    @Test func plainHttpOnLoopbackIsAllowed() async throws {
        let server = StubServer(host: "localhost") { _ in .response(status: 401, headers: Self.tarleChallenge) }
        let outcome = try await ServerDiscovery(transport: server.transport).discover("http://localhost:3000")
        #expect(outcome == .tarleMailServer(URL(string: "http://localhost:3000")!))
    }

    // MARK: normalization and suggestions

    @Test func normalizeAddsHttpsAndStripsPath() throws {
        #expect(try ServerDiscovery.normalize("mail.example.com") == URL(string: "https://mail.example.com")!)
        #expect(try ServerDiscovery.normalize("  Mail.Example.com/inbox?x=1#top ") == URL(string: "https://mail.example.com")!)
        #expect(try ServerDiscovery.normalize("https://user:pw@mail.example.com:8443/a/b") == URL(string: "https://mail.example.com:8443")!)
        #expect(try ServerDiscovery.normalize("http://127.0.0.1:3000/x") == URL(string: "http://127.0.0.1:3000")!)
    }

    @Test(arguments: ["", "   ", "ftp://mail.example.com", "https://", "not a host"])
    func normalizeRejectsGarbage(input: String) {
        #expect(throws: AuthError.invalidServerAddress) { try ServerDiscovery.normalize(input) }
    }

    @Test func normalizeRejectsPlainHttp() {
        #expect(throws: AuthError.insecureServer) { try ServerDiscovery.normalize("http://mail.example.com") }
    }

    @Test func suggestionsComeFromTheEmailDomain() {
        #expect(ServerDiscovery.suggestions(forEmail: "me@Example.com") == [
            URL(string: "https://mail.example.com")!, URL(string: "https://example.com")!,
        ])
        #expect(ServerDiscovery.suggestions(forEmail: "no-at-sign").isEmpty)
        #expect(ServerDiscovery.suggestions(forEmail: "me@localhost").isEmpty)
    }
}
