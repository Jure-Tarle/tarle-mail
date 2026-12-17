import Foundation

/// A response whose body arrives as lines while the server is still writing it (NDJSON).
public struct HTTPLineStream: Sendable {
    public var status: Int
    /// Header names as the server sent them; look them up case-insensitively with ``header(_:)``.
    public var headers: [String: String]
    /// The body split at `\n`, without the line breaks; empty lines are skipped. Throws ``HTTPError`` on a transport
    /// failure or an over-long line, and `CancellationError` when the consumer stops listening.
    public var lines: AsyncThrowingStream<String, any Error>

    public init(status: Int, headers: [String: String], lines: AsyncThrowingStream<String, any Error>) {
        self.status = status
        self.headers = headers
        self.lines = lines
    }

    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// A finished body split into lines: what a transport without streaming hands back.
    public static func splitting(_ response: HTTPResponse) -> HTTPLineStream {
        let lines = String(decoding: response.body, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true)
        return HTTPLineStream(status: response.status, headers: response.headers, lines: AsyncThrowingStream { continuation in
            for line in lines where !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continuation.yield(String(line))
            }
            continuation.finish()
        })
    }
}

/// A transport that can hand over a body line by line. Requests are never retried: a streamed call is not repeatable.
public protocol HTTPLineStreamingClient: Sendable {
    /// Returns once the response head has arrived. A non-2xx status throws the mapped ``HTTPError`` instead.
    func lines(_ request: HTTPRequest) async throws -> HTTPLineStream
}

/// Refuses or rewrites redirects with the same rules as ``RequestDelegate``.
private final class RedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        RequestDelegate.redirect(task: task, to: request)
    }
}

extension URLSessionHTTPClient: HTTPLineStreamingClient {
    /// The longest line accepted; a chat event with a long tool result stays far below.
    static let maxLineBytes = 1024 * 1024

    public func lines(_ request: HTTPRequest) async throws -> HTTPLineStream {
        if request.credential != nil, !Self.mayCarryCredential(request.url) {
            throw HTTPError.insecureTransport
        }
        let urlRequest = Self.urlRequest(for: request)
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: urlRequest, delegate: RedirectPolicy())
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw HTTPError.transport(error.code)
        }
        guard let http = response as? HTTPURLResponse else { throw HTTPError.transport(.badServerResponse) }
        let headers = Self.stringHeaders(http)
        guard (200..<300).contains(http.statusCode) else {
            var body = Data()
            for try await byte in bytes {
                body.append(byte)
                if body.count >= HTTPError.maxErrorBodyBytes { break }
            }
            throw HTTPError.from(status: http.statusCode, headers: headers, body: body)
        }
        let maxTotal = request.maxResponseBytes
        let lines = AsyncThrowingStream<String, any Error> { continuation in
            let reader = Task {
                var line = Data()
                var total = 0
                func flush() {
                    let text = String(decoding: line, as: UTF8.self)
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continuation.yield(text) }
                    line.removeAll(keepingCapacity: true)
                }
                do {
                    for try await byte in bytes {
                        total += 1
                        if total > maxTotal { throw HTTPError.responseTooLarge }
                        if byte == 0x0A {
                            flush()
                        } else {
                            line.append(byte)
                            if line.count > Self.maxLineBytes { throw HTTPError.responseTooLarge }
                        }
                    }
                    flush()
                    continuation.finish()
                } catch let error as URLError {
                    continuation.finish(throwing: error.code == .cancelled ? CancellationError() : HTTPError.transport(error.code))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
        return HTTPLineStream(status: http.statusCode, headers: headers, lines: lines)
    }
}
