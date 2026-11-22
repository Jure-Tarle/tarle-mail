import Foundation
import Synchronization
import TMModel
import TMNetworking

public struct JMAPUploadResponse: Decodable, Equatable, Sendable {
    public var accountId: String
    public var blobId: BlobRef
    public var type: String
    public var size: Int
}

extension JMAPClient {
    // MARK: Upload

    /// Uploads `data` (RFC 8620 section 6.1). Data above the session's `maxSizeUpload` (10 MB on the Tarle Mail
    /// server) is rejected with `JMAPError.uploadTooLarge` before anything is sent.
    public func upload(_ data: Data, type: String, name: String? = nil) async throws -> JMAPUploadResponse {
        let session = try await session()
        let limit = session.limits.maxSizeUpload
        guard data.count <= limit else { throw JMAPError.uploadTooLarge(size: data.count, limit: limit) }
        var headers = ["Content-Type": type, "Accept": "application/json"]
        if let name {
            let encoded = name.addingPercentEncoding(withAllowedCharacters: .jmapFilename) ?? ""
            headers["Content-Disposition"] = "attachment; filename*=UTF-8''\(encoded)"
        }
        let url = try session.uploadURL(accountId: try session.mailAccountID())
        // Not idempotent: a repeated upload leaves a second blob behind.
        let response = try await send(
            HTTPRequest(method: .post, url: url, headers: headers, body: data, credential: credential)
        )
        do {
            return try JMAPCoding.decoder().decode(JMAPUploadResponse.self, from: response.body)
        } catch {
            throw JMAPError.malformedResponse("Upload response: \(error)")
        }
    }

    // MARK: Download

    /// The URL for a blob (RFC 8620 section 6.2). Sending a request to it needs the bearer credential.
    public func downloadURL(blob: BlobRef, name: String, type: String) async throws -> URL {
        let session = try await session()
        return try session.downloadURL(accountId: try session.mailAccountID(), blob: blob, name: name, type: type)
    }

    /// Downloads a blob into a file at `destination`, replacing a file that is there. The body is streamed to disk
    /// by `URLSession`, never held in memory. The same https-or-loopback and redirect rules as ``URLSessionHTTPClient``
    /// apply: no credential over plain http, and none to another origin after a redirect.
    public func download(blob: BlobRef, name: String, type: String, to destination: URL) async throws {
        let url = try await downloadURL(blob: blob, name: name, type: type)
        let request = try authorizedGET(url, accept: "*/*")
        let redirects = RedirectPolicy()
        let temporary: URL
        let response: URLResponse
        do {
            (temporary, response) = try await transferSession.download(for: request, delegate: redirects)
        } catch let error as URLError {
            throw Self.transferError(error, redirects: redirects)
        }
        guard !redirects.refused, let http = response as? HTTPURLResponse else {
            try? FileManager.default.removeItem(at: temporary)
            throw redirects.refused ? JMAPError.http(.invalidRedirect) : JMAPError.http(.transport(.badServerResponse))
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = (try? Data(contentsOf: temporary).prefix(HTTPError.maxErrorBodyBytes)).map { Data($0) } ?? Data()
            try? FileManager.default.removeItem(at: temporary)
            throw JMAPError.mapping(Self.httpError(status: http.statusCode, response: http, body: body))
        }
        let files = FileManager.default
        if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
        try files.moveItem(at: temporary, to: destination)
    }

    // MARK: Shared with the event stream

    func authorizedGET(_ url: URL, accept: String) throws -> URLRequest {
        guard Self.mayCarryCredential(url) else { throw JMAPError.http(.insecureTransport) }
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(credential.bearerKey)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// https, or any scheme on a loopback host (local contract tests against http://localhost).
    static func mayCarryCredential(_ url: URL) -> Bool {
        if url.scheme?.lowercased() == "https" { return true }
        guard let host = url.host()?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1"].contains(host)
    }

    static func transferError(_ error: URLError, redirects: RedirectPolicy) -> any Error {
        if redirects.refused { return JMAPError.http(.invalidRedirect) }
        if error.code == .cancelled { return CancellationError() }
        return JMAPError.http(.transport(error.code))
    }

    /// The `HTTPError` the same status would produce in ``URLSessionHTTPClient``.
    static func httpError(status: Int, response: HTTPURLResponse, body: Data) -> HTTPError {
        switch status {
        case 401: .unauthorized(body: body)
        case 403: .forbidden(body: body)
        case 404: .notFound(body: body)
        case 413: .payloadTooLarge
        case 429:
            .rateLimited(
                retryAfter: (response.value(forHTTPHeaderField: "Retry-After")).flatMap { Int($0) }.map { .seconds($0) }
            )
        case 400..<500: .client(status: status, body: body)
        default: .server(status: status, body: body)
        }
    }
}

extension CharacterSet {
    /// RFC 3986 unreserved characters: what the upload `filename*` value may contain unescaped.
    static let jmapFilename = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )
}

/// Task delegate for downloads and the event stream: never leave https, never send the credential to another origin.
final class RedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    private let didRefuse = Mutex(false)

    var refused: Bool { didRefuse.withLock { $0 } }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let from = task.currentRequest?.url, let to = request.url,
              let toScheme = to.scheme?.lowercased(), ["http", "https"].contains(toScheme),
              !(from.scheme?.lowercased() == "https" && toScheme != "https")
        else {
            didRefuse.withLock { $0 = true }
            return nil
        }
        var next = request
        if JMAPSession.origin(of: from.absoluteString) == JMAPSession.origin(of: to.absoluteString) {
            if next.value(forHTTPHeaderField: "Authorization") == nil,
               let auth = task.currentRequest?.value(forHTTPHeaderField: "Authorization") {
                next.setValue(auth, forHTTPHeaderField: "Authorization")
            }
        } else {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        return next
    }
}
