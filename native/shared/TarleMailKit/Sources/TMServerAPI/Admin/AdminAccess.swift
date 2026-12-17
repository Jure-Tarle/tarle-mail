import Foundation
import TMNetworking

/// The admin token is not usable, so an admin route was not answered (or not even sent). The app asks for password
/// and second factor again (``MeAPI/startAdminSession(password:code:)``).
public enum AdminAccessError: Error, Equatable, Sendable {
    /// No token, a token past its expiry (nothing was sent), or the server's `403 Admin token required` /
    /// `403 Invalid admin token` (expired, revoked, replaced by a newer sign-in, or the account's rights changed).
    case tokenExpiredOrMissing

    static func isTokenRejection(_ message: String?) -> Bool {
        message == "Admin token required" || message == "Invalid admin token"
    }
}

/// Holds the admin token of the current sign-in in memory only. Its ``tokenProvider`` goes into
/// ``ServerAPIClient/init(baseURL:credential:http:adminToken:)``; once the token has expired it answers nil, and the
/// admin route groups then refuse to send (``AdminAccessError/tokenExpiredOrMissing``).
public actor AdminTokenStore {
    private let now: @Sendable () -> Date
    private var current: AdminSession?

    public init(now: @escaping @Sendable () -> Date = { .now }) {
        self.now = now
    }

    /// Replaces the stored session (a new sign-in revokes the previous token on the server too).
    public func store(_ session: AdminSession) {
        current = session
    }

    /// Forgets the token, for example after ``MeAPI/endAdminSession(token:)``.
    public func clear() {
        current = nil
    }

    /// The live session, or nil when there is none or it has expired. An expired one is dropped.
    public func session() -> AdminSession? {
        guard let session = current else { return nil }
        guard !session.isExpired(at: now()) else {
            current = nil
            return nil
        }
        return session
    }

    /// The token to send, or nil when there is none or it has expired.
    public func token() -> String? {
        session()?.token
    }

    public nonisolated var tokenProvider: ServerAPIClient.AdminTokenProvider {
        { [self] in await token() }
    }
}

// MARK: Transport for the admin route groups

extension ServerAPIClient {
    /// A bodyless admin call: sends `X-Tarle-Admin-Token`, or throws ``AdminAccessError/tokenExpiredOrMissing`` without sending.
    func adminRequest(
        _ method: HTTPMethod, _ path: [String], query: [URLQueryItem] = [], idempotent: Bool? = nil
    ) async throws -> HTTPResponse {
        try await perform(method, path, query: query, idempotent: idempotent, admin: true, requireAdminToken: true)
    }

    func adminRequest(
        _ method: HTTPMethod, _ path: [String], query: [URLQueryItem] = [], body: some Encodable, idempotent: Bool? = nil
    ) async throws -> HTTPResponse {
        try await perform(method, path, query: query, body: body, idempotent: idempotent, admin: true, requireAdminToken: true)
    }

    func adminGet<T: Decodable>(_ path: [String], query: [URLQueryItem] = [], as type: T.Type = T.self) async throws -> T {
        try decode(try await adminRequest(.get, path, query: query))
    }

    func adminSend<T: Decodable>(
        _ method: HTTPMethod, _ path: [String], body: some Encodable, idempotent: Bool? = nil, as type: T.Type = T.self
    ) async throws -> T {
        try decode(try await adminRequest(method, path, body: body, idempotent: idempotent))
    }
}

/// `409` of the domain routes when another mail service's MX records would shadow the one being added. Nothing was
/// deleted; ask the admin and repeat the request with `replaceMx` (`replaceMxRecords` when connecting a domain).
public struct MXConflictError: Error, Equatable, Sendable {
    public struct Record: Hashable, Decodable, Sendable {
        public var content: String
        public var priority: Int?
    }

    /// `MX_CONFLICT` (provider choice, receiving setup) or `MX_RECORDS_CONFLICT` (connecting a domain).
    public var code: String
    public var message: String?
    /// The foreign records; empty when the server did not list them (connecting a domain).
    public var records: [Record]

    private struct Body: Decodable {
        var error: String?
        var code: String?
        var records: [Record]?
    }

    init?(body: Data) {
        guard let parsed = try? JSONDecoder().decode(Body.self, from: body),
            let code = parsed.code, code == "MX_CONFLICT" || code == "MX_RECORDS_CONFLICT"
        else { return nil }
        self.code = code
        message = parsed.error
        records = parsed.records ?? []
    }
}
