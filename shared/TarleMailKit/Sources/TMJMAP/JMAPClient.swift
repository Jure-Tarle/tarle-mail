import Foundation
import TMModel
import TMNetworking

/// JMAP client for one server and one credential. Calls go through the injected ``HTTPClient``; blob downloads
/// and the event stream use their own `URLSession` (``transferSession``) because they stream.
public actor JMAPClient {
    public let serverURL: URL
    let credential: Credential
    let http: any HTTPClient
    let transferSession: URLSession
    private var cachedSession: JMAPSession?

    /// - Parameter transferConfiguration: for downloads and the event stream. Tests add a `URLProtocol` stub here.
    public init(
        serverURL: URL, credential: Credential, http: any HTTPClient,
        transferConfiguration: URLSessionConfiguration = URLSessionHTTPClient.makeConfiguration()
    ) {
        self.serverURL = serverURL
        self.credential = credential
        self.http = http
        self.transferSession = URLSession(configuration: transferConfiguration)
    }

    deinit {
        transferSession.finishTasksAndInvalidate()
    }

    // MARK: Session

    /// The cached Session, fetched from `/.well-known/jmap` (a 301 to `/jmap/session`) when there is none yet or
    /// when a response reported another `sessionState`.
    public func session(refresh: Bool = false) async throws -> JMAPSession {
        if !refresh, let cachedSession { return cachedSession }
        guard let url = URL(string: "/.well-known/jmap", relativeTo: serverURL)?.absoluteURL else {
            throw JMAPError.invalidSession("Invalid server URL")
        }
        let request = HTTPRequest(method: .get, url: url, headers: ["Accept": "application/json"], credential: credential)
        let response = try await send(request)
        let session: JMAPSession
        do {
            session = try JMAPCoding.decoder().decode(JMAPSession.self, from: response.body)
        } catch {
            throw JMAPError.malformedResponse("Session: \(error)")
        }
        try session.validateOrigin(matching: serverURL)
        cachedSession = session
        return session
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        do {
            return try await http.send(request)
        } catch let error as HTTPError {
            throw JMAPError.mapping(error)
        }
    }

    // MARK: Calls

    /// Runs one typed call, split at the server limits when it exceeds them.
    public func call<Method: JMAPMethod>(_ method: Method) async throws -> Method.Response {
        var builder = JMAPRequestBuilder()
        let handle = builder.add(method)
        return try await execute(builder).result(of: handle)
    }

    /// Sends the calls of `builder`, in as many requests as the limits need, one after the other.
    /// Method-level errors do not throw here; they surface when a result is read from the response.
    public func execute(_ builder: JMAPRequestBuilder) async throws -> JMAPResponse {
        let session = try await session()
        let limits = session.limits
        let plan = try builder.plan(accountId: try session.mailAccountID(), limits: limits)

        var invocations: [JMAPInvocation] = []
        var createdIds: [String: String] = [:]
        var sessionState = session.state
        for planned in plan.requests {
            let request = JMAPRequest(
                using: planned.using, methodCalls: planned.invocations, createdIds: createdIds.isEmpty ? nil : createdIds
            )
            let body: Data
            do {
                body = try JMAPCoding.encoder().encode(request)
            } catch {
                throw JMAPError.malformedResponse("Request cannot be encoded: \(error)")
            }
            guard body.count <= limits.maxSizeRequest else {
                throw JMAPError.requestTooLarge(size: body.count, limit: limits.maxSizeRequest)
            }
            // Read-only calls are marked repeatable so the transport may retry them; writes never are.
            let response = try await send(
                HTTPRequest(
                    method: .post, url: session.apiUrl,
                    headers: ["Content-Type": "application/json", "Accept": "application/json"], body: body,
                    credential: credential, idempotent: planned.isReadOnly
                )
            )
            let envelope: Envelope
            do {
                envelope = try JMAPCoding.decoder().decode(Envelope.self, from: response.body)
            } catch {
                throw JMAPError.malformedResponse("Response: \(error)")
            }
            invocations += envelope.methodResponses
            createdIds.merge(envelope.createdIds ?? [:]) { _, new in new }
            sessionState = envelope.sessionState
        }
        if sessionState != session.state { cachedSession = nil }
        return JMAPResponse(
            invocations: invocations, sessionState: sessionState, createdIds: createdIds, partIds: plan.partIds
        )
    }

    private struct Envelope: Decodable {
        var methodResponses: [JMAPInvocation]
        var createdIds: [String: String]?
        var sessionState: String
    }

    // MARK: Convenience

    /// One request: `Email/query`, then `Email/get` of the ids it returned (RFC 8620 section 3.7 back-reference).
    /// The query is capped at `maxObjectsInGet`, because a referenced get cannot be split.
    public func queryAndGetEmails(
        filter: EmailFilter? = nil, sort: [JMAPComparator] = [.receivedAt()], position: Int? = nil, limit: Int? = nil,
        properties: [String]? = EmailProperties.summary
    ) async throws -> (query: JMAPQueryResponse, emails: [JMAPEmail]) {
        let maxGet = try await session().limits.maxObjectsInGet
        var builder = JMAPRequestBuilder()
        let query = builder.add(
            EmailQuery(filter: filter, sort: sort, position: position, limit: min(limit ?? maxGet, maxGet))
        )
        let get = builder.add(EmailGet(ids: query.ids(), properties: properties))
        let response = try await execute(builder)
        return (try response.result(of: query), try response.result(of: get).list)
    }
}
