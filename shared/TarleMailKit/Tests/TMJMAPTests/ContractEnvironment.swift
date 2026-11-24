import Foundation
import Testing
import TMNetworking
import TMJMAP

/// Contract tests run against a local Tarle Mail server (`scripts/contract-server.sh start`) and read their
/// test-only fixture credentials from the file `TM_CONTRACT_ENV` points to (`.contract.env`, not checked in).
/// Without it every contract test is skipped. (TMAuthTests has the same helper; the test targets do not share code.)
struct ContractEnvironment: Sendable {
    struct MissingValue: Error, CustomStringConvertible {
        var key: String
        var description: String { "\(key) is missing from the contract environment file; run scripts/contract-server.sh seed" }
    }

    static let skipMessage: Comment =
        "Contract tests need a local server: scripts/contract-server.sh start, then TM_CONTRACT_ENV=$PWD/.contract.env"

    static let current: ContractEnvironment? = {
        guard let path = ProcessInfo.processInfo.environment["TM_CONTRACT_ENV"], !path.isEmpty,
              let text = try? String(contentsOfFile: path, encoding: .utf8)
        else { return nil }
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            guard let separator = line.firstIndex(of: "=") else { continue }
            values[String(line[..<separator])] = String(line[line.index(after: separator)...])
        }
        return ContractEnvironment(values: values)
    }()

    static var isConfigured: Bool { current != nil }

    var values: [String: String]

    func value(_ key: String) throws -> String {
        guard let value = values[key], !value.isEmpty else { throw MissingValue(key: key) }
        return value
    }

    func serverURL() throws -> URL {
        guard let url = URL(string: try value("TM_CONTRACT_SERVER")) else { throw MissingValue(key: "TM_CONTRACT_SERVER") }
        return url
    }

    static func required() throws -> ContractEnvironment {
        try #require(current, "TM_CONTRACT_ENV is not set")
    }
}

/// Signs the fixture user in once per test run (the device login allows 10 attempts a minute) and hands out
/// JMAP clients. TMJMAP does not depend on TMAuth, so this posts to `/api/auth/device` itself.
actor ContractSignIn {
    static let shared = ContractSignIn()

    private struct Body: Encodable {
        var email: String
        var password: String
        var deviceName = "Contract test"
        var scopes = ["mail:extras"]
    }

    private struct Answer: Decodable {
        var key: String
    }

    // A task, not a plain value: actor methods are reentrant, so concurrent tests would otherwise each sign in.
    private var keyTask: Task<String, any Error>?

    func client(environment: ContractEnvironment) async throws -> JMAPClient {
        JMAPClient(
            serverURL: try environment.serverURL(), credential: Credential(bearerKey: try await key(environment: environment)),
            http: URLSessionHTTPClient())
    }

    /// The device key of the fixture user (scope `mail:extras`).
    func key(environment: ContractEnvironment) async throws -> String {
        let server = try environment.serverURL()
        let http = URLSessionHTTPClient()
        let signIn: Task<String, any Error>
        if let keyTask {
            signIn = keyTask
        } else {
            let request = try HTTPRequest.json(
                .post, url: server.appending(path: "api/auth/device"),
                body: Body(email: try environment.value("TM_USER_EMAIL"), password: try environment.value("TM_USER_PASSWORD")))
            signIn = Task {
                do {
                    return try await http.send(request, as: Answer.self).key
                } catch HTTPError.rateLimited(let retryAfter) {
                    try await Task.sleep(for: retryAfter ?? .seconds(60))
                    return try await http.send(request, as: Answer.self).key
                }
            }
            keyTask = signIn
        }
        return try await signIn.value
    }
}
