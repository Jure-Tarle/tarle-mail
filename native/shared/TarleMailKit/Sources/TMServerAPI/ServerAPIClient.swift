import Foundation
import TMNetworking

/// Typed client for the `/api/v1` routes of one Tarle Mail server (docs/native-api*.md in the web repo).
/// Calls throw ``APIError`` (or `CancellationError`).
public struct ServerAPIClient: Sendable {
    public typealias AdminTokenProvider = @Sendable () async -> String?

    public let baseURL: URL
    private let credential: Credential
    private let http: any HTTPClient
    private let adminToken: AdminTokenProvider?

    /// `adminToken` supplies the `X-Tarle-Admin-Token` step-up token. It is sent only on admin routes.
    public init(baseURL: URL, credential: Credential, http: any HTTPClient, adminToken: AdminTokenProvider? = nil) {
        self.baseURL = baseURL
        self.credential = credential
        self.http = http
        self.adminToken = adminToken
    }

    public var me: MeAPI { MeAPI(client: self) }
    public var mailExtras: MailExtrasAPI { MailExtrasAPI(client: self) }
    public var settings: SettingsAPI { SettingsAPI(client: self) }
    public var remoteImages: RemoteImageProxy { RemoteImageProxy(baseURL: baseURL) }
    public var contacts: ContactsAPI { ContactsAPI(client: self) }
    public var drive: DriveAPI { DriveAPI(client: self) }
    public var adminUsers: AdminUsersAPI { AdminUsersAPI(client: self) }
    public var adminDomains: AdminDomainsAPI { AdminDomainsAPI(client: self) }
    public var adminSystem: AdminSystemAPI { AdminSystemAPI(client: self) }
    public var agent: AgentAPI { AgentAPI(client: self) }

    // MARK: Transport

    /// `idempotent` defaults to the method's semantics (GET, PUT, DELETE true; POST, PATCH false).
    /// `headers` override the defaults (`Accept: application/json`, and `Content-Type: application/json` with a body).
    /// `maxResponseBytes` raises the transport's cap for answers that are not small JSON.
    /// `admin` sends the admin token when there is one. `requireAdminToken` additionally refuses to send the request
    /// without one (`AdminAccessError.tokenExpiredOrMissing`); the admin route groups set both.
    func perform(
        _ method: HTTPMethod,
        _ path: [String],
        query: [URLQueryItem] = [],
        rawBody: Data? = nil,
        headers extraHeaders: [String: String] = [:],
        maxResponseBytes: Int? = nil,
        idempotent: Bool? = nil,
        admin: Bool = false,
        requireAdminToken: Bool = false
    ) async throws -> HTTPResponse {
        var url = path.reduce(baseURL) { $0.appending(component: $1) }
        if !query.isEmpty { url.append(queryItems: query) }
        var headers = ["Accept": "application/json"]
        if rawBody != nil { headers["Content-Type"] = "application/json" }
        headers.merge(extraHeaders) { _, new in new }
        if admin {
            if let token = await adminToken?() {
                headers["X-Tarle-Admin-Token"] = token
            } else if requireAdminToken {
                throw AdminAccessError.tokenExpiredOrMissing
            }
        }
        var request = HTTPRequest(
            method: method, url: url, headers: headers, body: rawBody, credential: credential, idempotent: idempotent
        )
        if let maxResponseBytes { request.maxResponseBytes = maxResponseBytes }
        do {
            return try await http.send(request)
        } catch let error as HTTPError {
            if admin {
                if case .client(409, let body) = error, let conflict = MXConflictError(body: body) { throw conflict }
                if case .forbidden(let body) = error, AdminAccessError.isTokenRejection(ServerErrorBody.message(in: body)) {
                    throw AdminAccessError.tokenExpiredOrMissing
                }
            }
            throw APIError.map(error)
        }
    }

    func perform(
        _ method: HTTPMethod,
        _ path: [String],
        query: [URLQueryItem] = [],
        body: some Encodable,
        idempotent: Bool? = nil,
        admin: Bool = false,
        requireAdminToken: Bool = false
    ) async throws -> HTTPResponse {
        let data: Data
        do {
            data = try ServerCoding.encoder().encode(body)
        } catch {
            throw APIError.other(.decoding(String(describing: error)))
        }
        return try await perform(
            method, path, query: query, rawBody: data, idempotent: idempotent, admin: admin, requireAdminToken: requireAdminToken)
    }

    func decode<T: Decodable>(_ response: HTTPResponse, as type: T.Type = T.self) throws -> T {
        do {
            return try ServerCoding.decoder().decode(type, from: response.body)
        } catch {
            throw APIError.other(.decoding(String(describing: error)))
        }
    }

    /// A call with a JSON body whose answer is read line by line (NDJSON). A transport without streaming hands back
    /// the whole body at once, split into the same lines. Never retried.
    func lines(_ method: HTTPMethod, _ path: [String], body: some Encodable) async throws -> HTTPLineStream {
        let data: Data
        do {
            data = try ServerCoding.encoder().encode(body)
        } catch {
            throw APIError.other(.decoding(String(describing: error)))
        }
        let url = path.reduce(baseURL) { $0.appending(component: $1) }
        let request = HTTPRequest(
            method: method, url: url, headers: ["Accept": "application/x-ndjson", "Content-Type": "application/json"], body: data,
            credential: credential, idempotent: false)
        do {
            guard let streaming = http as? any HTTPLineStreamingClient else {
                return HTTPLineStream.splitting(try await http.send(request))
            }
            let stream = try await streaming.lines(request)
            // Transport failures while reading surface as APIError too.
            let lines = AsyncThrowingStream<String, any Error> { continuation in
                let reader = Task {
                    do {
                        for try await line in stream.lines { continuation.yield(line) }
                        continuation.finish()
                    } catch let error as HTTPError {
                        continuation.finish(throwing: APIError.map(error))
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in reader.cancel() }
            }
            return HTTPLineStream(status: stream.status, headers: stream.headers, lines: lines)
        } catch let error as HTTPError {
            throw APIError.map(error)
        }
    }

    /// GET (or any bodyless call) that decodes a JSON answer.
    func get<T: Decodable>(_ path: [String], query: [URLQueryItem] = [], as type: T.Type = T.self) async throws -> T {
        try decode(try await perform(.get, path, query: query))
    }

    /// A call with a JSON body that decodes a JSON answer.
    func send<T: Decodable>(
        _ method: HTTPMethod, _ path: [String], body: some Encodable, idempotent: Bool? = nil, as type: T.Type = T.self
    ) async throws -> T {
        try decode(try await perform(method, path, body: body, idempotent: idempotent))
    }
}

/// `{ "ok": true }`: the answer of calls that only confirm.
struct OKResponse: Decodable {
    let ok: Bool
}
