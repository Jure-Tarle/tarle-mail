import CryptoKit
import Foundation
import TMNetworking
import TMServerAPI
import Testing

extension Tag {
    /// Runs against a live local server (`scripts/contract-server.sh start`, then `TM_CONTRACT_ENV=$PWD/.contract.env`).
    /// Without the environment file every contract test is skipped.
    @Tag static var contract: Self
}

/// Fixture credentials of the local contract server, read from the file `TM_CONTRACT_ENV` points to.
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

    static func required() throws -> ContractEnvironment {
        try #require(current, "TM_CONTRACT_ENV is not set")
    }

    var values: [String: String]

    func value(_ key: String) throws -> String {
        guard let value = values[key], !value.isEmpty else { throw MissingValue(key: key) }
        return value
    }

    func serverURL() throws -> URL {
        guard let url = URL(string: try value("TM_CONTRACT_SERVER")) else { throw MissingValue(key: "TM_CONTRACT_SERVER") }
        return url
    }
}

/// The fixture accounts of docs/native-test-fixtures.md (web repo) under the prefixes `.contract.env` uses.
enum FixtureAccount: String, Sendable {
    case user = "TM_USER"
    case delegatedAdmin = "TM_DELEGATED_ADMIN"
    case drive = "TM_DRIVE"
    case noDrive = "TM_NODRIVE"
    case admin = "TM_ADMIN"
}

/// Signs fixture accounts in and hands out `ServerAPIClient`s. The device login allows 10 attempts a minute, so a key is
/// issued once per account and scope list and kept for the run. `/api/v1` is plain REST, so TMAuth is not involved.
actor ContractSession {
    static let shared = ContractSession()

    /// The scopes the apps ask for at sign-in (plans/03 S2); `drive` is dropped by the server for an account with Drive off.
    static let appScopes = ["mail:extras", "settings", "contacts", "drive"]

    private struct Body: Encodable {
        var email: String
        var password: String
        var deviceName = "Contract test"
        var scopes: [String]
    }

    private struct Answer: Decodable {
        var key: String
    }

    // Tasks, not plain values: actor methods are reentrant, so concurrent tests would otherwise each sign in.
    private var keys: [String: Task<String, any Error>] = [:]
    private var adminTokens: [String: Task<String, any Error>] = [:]

    func key(_ account: FixtureAccount, scopes: [String] = ContractSession.appScopes) async throws -> String {
        let environment = try ContractEnvironment.required()
        let id = account.rawValue + ":" + scopes.joined(separator: ",")
        if let existing = keys[id] { return try await existing.value }
        let server = try environment.serverURL()
        let request = try HTTPRequest.json(
            .post, url: server.appending(path: "api/auth/device"),
            body: Body(
                email: try environment.value("\(account.rawValue)_EMAIL"),
                password: try environment.value("\(account.rawValue)_PASSWORD"), scopes: scopes))
        let task = Task {
            let http = URLSessionHTTPClient(retryPolicy: RetryPolicy(maxRetries: 0))
            do {
                return try await http.send(request, as: Answer.self).key
            } catch HTTPError.rateLimited(let retryAfter) {
                try await Task.sleep(for: retryAfter ?? .seconds(60))
                return try await http.send(request, as: Answer.self).key
            }
        }
        keys[id] = task
        return try await task.value
    }

    /// The 12-hour admin token of `account` (needs the password and the fixture TOTP, see `scripts/contract-server.sh`).
    /// A second sign-in on the same key revokes the first token, so the task is stored before anything is awaited.
    func adminToken(_ account: FixtureAccount) async throws -> String {
        if let existing = adminTokens[account.rawValue] { return try await existing.value }
        let task = Task { try await self.signInAdmin(account) }
        adminTokens[account.rawValue] = task
        return try await task.value
    }

    private func signInAdmin(_ account: FixtureAccount) async throws -> String {
        let environment = try ContractEnvironment.required()
        let key = try await key(account, scopes: [])
        let password = try environment.value("\(account.rawValue)_PASSWORD")
        let secret = try environment.value("TM_ADMIN_TOTP_SECRET")
        let api = ServerAPIClient(
            baseURL: try environment.serverURL(), credential: Credential(bearerKey: key),
            http: URLSessionHTTPClient(retryPolicy: RetryPolicy(maxRetries: 0)))
        let code = try #require(TOTP.code(secret: secret))
        do {
            return try await api.me.startAdminSession(password: password, code: code).token
        } catch AdminSessionError.rateLimited(let retryAfter) {
            try await Task.sleep(for: retryAfter ?? .seconds(60))
            return try await api.me.startAdminSession(password: password, code: code).token
        }
    }

    func client(_ account: FixtureAccount, scopes: [String] = ContractSession.appScopes) async throws -> ServerAPIClient {
        try Self.client(key: try await key(account, scopes: scopes))
    }

    /// An admin-capable client: the account's device key plus its admin token.
    func adminClient(_ account: FixtureAccount = .admin) async throws -> ServerAPIClient {
        let token = try await adminToken(account)
        return try Self.client(key: try await key(account, scopes: []), adminToken: token)
    }

    static func client(key: String, adminToken: String? = nil) throws -> ServerAPIClient {
        let server = try ContractEnvironment.required().serverURL()
        return ServerAPIClient(
            baseURL: server, credential: Credential(bearerKey: key),
            http: URLSessionHTTPClient(retryPolicy: RetryPolicy(maxRetries: 0)),
            adminToken: adminToken.map { token in { @Sendable () async -> String? in token } })
    }
}

/// One request that bypasses the typed client, for answers it cannot provoke (a malformed body, a value the types forbid).
struct RawAnswer: Sendable {
    var status: Int
    var body: Data

    var error: String? {
        (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? String
    }
}

func raw(
    _ method: String, _ path: String, key: String?, body: String? = nil, adminToken: String? = nil
) async throws -> RawAnswer {
    let server = try ContractEnvironment.required().serverURL()
    var request = URLRequest(url: try #require(URL(string: path, relativeTo: server)))
    request.httpMethod = method
    if let key { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
    if let adminToken { request.setValue(adminToken, forHTTPHeaderField: "X-Tarle-Admin-Token") }
    if let body {
        request.httpBody = Data(body.utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    let (data, response) = try await URLSession.shared.data(for: request)
    return RawAnswer(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data)
}

/// A key the server has never issued.
let unknownKey = "ep_contract_unknown_key_0000000000000000"

/// 401: a call with a key the server does not know.
func expectUnauthorized<T>(
    sourceLocation: SourceLocation = #_sourceLocation, _ call: @Sendable (ServerAPIClient) async throws -> T
) async throws {
    let client = try ContractSession.client(key: unknownKey, adminToken: "contract-admin-token")
    await #expect(throws: APIError.unauthorized(message: "Unauthorized"), sourceLocation: sourceLocation) { _ = try await call(client) }
}

/// 403: a call with a key that carries only `jmap`.
func expectForbidden<T>(
    sourceLocation: SourceLocation = #_sourceLocation, _ call: @Sendable (ServerAPIClient) async throws -> T
) async throws {
    let client = try await ContractSession.shared.client(.user, scopes: [])
    await #expect(throws: APIError.forbidden(message: "Forbidden"), sourceLocation: sourceLocation) { _ = try await call(client) }
}

extension Optional where Wrapped == APIError {
    var isBadRequest: Bool {
        if case .badRequest? = self { return true }
        return false
    }

    var isNotFound: Bool {
        if case .notFound? = self { return true }
        return false
    }

    var isForbidden: Bool {
        if case .forbidden? = self { return true }
        return false
    }

    var isConflict: Bool {
        if case .conflict? = self { return true }
        return false
    }
}

/// A name no earlier run used, so reruns against the same seed do not collide.
func uniqueName(_ prefix: String) -> String {
    "\(prefix)-\(UUID().uuidString.prefix(8).lowercased())"
}

/// RFC 6238 time-based one-time password, HMAC-SHA1, 6 digits, 30 s steps (what the admin session checks).
enum TOTP {
    static func code(secret base32: String, at date: Date = Date(), step: TimeInterval = 30, digits: Int = 6) -> String? {
        guard let key = decodeBase32(base32) else { return nil }
        var counter = UInt64(date.timeIntervalSince1970 / step).bigEndian
        let message = withUnsafeBytes(of: &counter) { Data($0) }
        let mac = Data(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: SymmetricKey(data: key)))
        let offset = Int(mac[mac.count - 1] & 0x0f)
        let truncated =
            (UInt32(mac[offset] & 0x7f) << 24) | (UInt32(mac[offset + 1]) << 16) | (UInt32(mac[offset + 2]) << 8)
            | UInt32(mac[offset + 3])
        var modulus: UInt32 = 1
        for _ in 0..<digits { modulus *= 10 }
        let number = String(truncated % modulus)
        return String(repeating: "0", count: digits - number.count) + number
    }

    static func decodeBase32(_ text: String) -> Data? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var buffer: UInt32 = 0
        var bits = 0
        var result = Data()
        for character in text.uppercased() where character != "=" && character != " " {
            guard let index = alphabet.firstIndex(of: character) else { return nil }
            buffer = ((buffer << 5) | UInt32(index)) & 0xffff
            bits += 5
            if bits >= 8 {
                bits -= 8
                result.append(UInt8((buffer >> UInt32(bits)) & 0xff))
            }
        }
        return result
    }
}
