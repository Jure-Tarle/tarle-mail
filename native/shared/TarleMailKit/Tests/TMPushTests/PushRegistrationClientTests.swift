import Foundation
import Synchronization
import Testing
import TMNetworking
@testable import TMPush

private final class StubHTTPClient: HTTPClient {
    let requests = Mutex<[HTTPRequest]>([])
    private let result: Result<HTTPResponse, HTTPError>

    init(_ result: Result<HTTPResponse, HTTPError>) { self.result = result }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.withLock { $0.append(request) }
        return try result.get()
    }
}

@Suite struct PushRegistrationClientTests {
    private let base = URL(string: "https://mail.example.com")!
    private let token = String(repeating: "ab12", count: 16)
    private var publicKey: String { NodeVector.devicePublicKey }

    private func makeClient(_ result: Result<HTTPResponse, HTTPError>) -> (PushRegistrationClient, StubHTTPClient) {
        let stub = StubHTTPClient(result)
        return (PushRegistrationClient(baseURL: base, credential: Credential(bearerKey: "k"), http: stub), stub)
    }

    private func ok(_ body: String) -> Result<HTTPResponse, HTTPError> {
        .success(HTTPResponse(status: 200, headers: ["content-type": "application/json"], body: Data(body.utf8)))
    }

    private func registration(publicKey: String?? = nil, accountRef: String? = "acc-1") -> PushRegistration {
        PushRegistration(token: token, environment: .sandbox, topic: "com.example.tarlemail", publicKey: publicKey ?? self.publicKey, previews: true, accountRef: accountRef)
    }

    @Test func registerSendsServerSchemaBody() async throws {
        let (client, stub) = makeClient(ok(#"{"ok":true,"deliverable":true}"#))
        let result = try await client.register(registration())
        #expect(result == PushRegistrationResult(ok: true, deliverable: true))

        let request = try #require(stub.requests.withLock { $0.first })
        #expect(request.method == .put)
        #expect(request.url.absoluteString == "https://mail.example.com/api/mobile/push")
        #expect(request.credential == Credential(bearerKey: "k"))
        #expect(request.headers["Content-Type"] == "application/json")
        let data = try #require(request.body)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object as NSDictionary == [
            "platform": "apns",
            "token": token,
            "environment": "sandbox",
            "topic": "com.example.tarlemail",
            "publicKey": publicKey,
            "previews": true,
            "accountRef": "acc-1",
        ] as NSDictionary)
    }

    @Test func bodyUsesNullPublicKeyAndOmitsAccountRef() async throws {
        let (client, stub) = makeClient(ok(#"{"ok":true,"deliverable":false}"#))
        let result = try await client.register(registration(publicKey: .some(nil), accountRef: nil))
        #expect(result.deliverable == false)
        let body = try #require(stub.requests.withLock { $0.first?.body })
        let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(object["publicKey"] is NSNull)
        #expect(object["accountRef"] == nil)
    }

    @Test func unregisterSendsDelete() async throws {
        let (client, stub) = makeClient(ok(#"{"ok":true}"#))
        try await client.unregister()
        let request = try #require(stub.requests.withLock { $0.first })
        #expect(request.method == .delete)
        #expect(request.url.path == "/api/mobile/push")
        #expect(request.body == nil)
        #expect(request.credential == Credential(bearerKey: "k"))
    }

    @Test func httpErrorsPropagate() async {
        let (client, _) = makeClient(.failure(.unauthorized(body: Data())))
        await #expect(throws: HTTPError.unauthorized(body: Data())) { try await client.register(registration()) }
        await #expect(throws: HTTPError.unauthorized(body: Data())) { try await client.unregister() }
    }

    @Test func invalidTokenIsRejectedBeforeAnyRequest() async {
        let (client, stub) = makeClient(ok(#"{"ok":true,"deliverable":true}"#))
        for bad in [String(repeating: "a", count: 31), String(repeating: "a", count: 201), String(repeating: "g", count: 40), "mfr1." + String(repeating: "a", count: 30)] {
            var value = registration()
            value.token = bad
            await #expect(throws: PushError.invalidDeviceToken) { try await client.register(value) }
        }
        #expect(stub.requests.withLock { $0.isEmpty })
    }

    @Test func tokenLengthBoundsAreAccepted() throws {
        for count in [32, 200] {
            var value = registration()
            value.token = String(repeating: "Af", count: count / 2)
            try PushRegistrationClient.validate(value)
        }
    }

    @Test func otherFieldsAreValidated() {
        var value = registration()
        value.topic = "ab"
        #expect(throws: PushError.invalidRegistration(field: "topic")) { try PushRegistrationClient.validate(value) }
        value = registration(accountRef: "")
        #expect(throws: PushError.invalidRegistration(field: "accountRef")) { try PushRegistrationClient.validate(value) }
        value = registration(publicKey: .some(Data(repeating: 4, count: 64).base64EncodedString()))
        #expect(throws: PushError.invalidRegistration(field: "publicKey")) { try PushRegistrationClient.validate(value) }
        value = registration(publicKey: .some(Data(repeating: 3, count: 65).base64EncodedString()))
        #expect(throws: PushError.invalidRegistration(field: "publicKey")) { try PushRegistrationClient.validate(value) }
    }

    @Test func hexTokenIsLowercase() {
        #expect(PushRegistration.hexToken(from: Data([0x00, 0xAB, 0xFF])) == "00abff")
    }
}
