import Foundation
import Testing
import TMNetworking
import TMServerAPI

extension Tag {
    /// Runs against a live server: set `TM_CONTRACT_SERVER` (for example `http://localhost:3000`) and `TM_CONTRACT_KEY`
    /// (a device key). Without `TM_CONTRACT_SERVER` these tests are skipped.
    @Tag static var contract: Self
}

private let contractServer = ProcessInfo.processInfo.environment["TM_CONTRACT_SERVER"].flatMap { URL(string: $0) }
private let contractKey = ProcessInfo.processInfo.environment["TM_CONTRACT_KEY"]

private func liveClient(key: String) -> ServerAPIClient {
    ServerAPIClient(
        baseURL: contractServer!, credential: Credential(bearerKey: key),
        http: URLSessionHTTPClient(retryPolicy: RetryPolicy(maxRetries: 0)))
}

@Suite("Contract.me", .tags(.contract), .enabled(if: contractServer != nil, "TM_CONTRACT_SERVER is not set"))
struct ContractMeTests {
    @Test func meReturnsTheKeysAccount() async throws {
        let key = try #require(contractKey, "TM_CONTRACT_KEY is not set")
        let me = try await liveClient(key: key).me.profile()
        #expect(!me.id.isEmpty && me.email.contains("@"))
        #expect(me.scopes.contains("jmap"))
        #expect(me.attachmentPolicy.maxMb > 0)
    }

    @Test func unknownKeyIsUnauthorized() async throws {
        await #expect(throws: APIError.unauthorized(message: "Unauthorized")) {
            try await liveClient(key: "tm_invalid_contract_key").me.profile()
        }
    }
}
