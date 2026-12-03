import Foundation
import Synchronization

/// Per-request delegate. Enforces the redirect policy (never send `Authorization` to another origin,
/// never leave https) and collects the body in the chunks URLSession delivers, within a byte limit.
final class RequestDelegate: NSObject, URLSessionDataDelegate, Sendable {
    struct Outcome {
        var response: HTTPURLResponse?
        var body = Data()
        var refusedRedirect = false
        /// A 2xx body exceeded `maxBytes`.
        var overflow = false
        /// The task was cancelled by this delegate (overflow, or an error body hit its cap).
        var cancelledByUs = false
    }

    private let maxBytes: Int
    private let state = Mutex(Outcome())
    private let continuation = Mutex<CheckedContinuation<Void, any Error>?>(nil)

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    var outcome: Outcome { state.withLock { $0 } }

    /// Runs `task` with this object as its delegate; returns when it completes, throws its transport error.
    func run(_ task: URLSessionDataTask) async throws {
        task.delegate = self
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (next: CheckedContinuation<Void, any Error>) in
                continuation.withLock { $0 = next }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let next = continuation.withLock { current in
            defer { current = nil }
            return current
        }
        if let error { next?.resume(throwing: error) } else { next?.resume() }
    }

    // MARK: Redirects

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let next = Self.redirect(task: task, to: request) else {
            state.withLock { $0.refusedRedirect = true }
            return nil
        }
        return next
    }

    /// The request to follow a redirect with, or nil to refuse it. Shared with the streaming transport.
    static func redirect(task: URLSessionTask, to request: URLRequest) -> URLRequest? {
        guard let from = task.currentRequest?.url, let to = request.url,
              let toScheme = to.scheme?.lowercased(), ["http", "https"].contains(toScheme),
              !(from.scheme?.lowercased() == "https" && toScheme != "https")
        else {
            return nil
        }
        var next = request
        if Self.sameOrigin(from, to) {
            if next.value(forHTTPHeaderField: "Authorization") == nil,
               let auth = task.currentRequest?.value(forHTTPHeaderField: "Authorization") {
                next.setValue(auth, forHTTPHeaderField: "Authorization")
            }
        } else {
            // URLSession keeps custom headers on redirects, so every credential header must be removed here.
            for header in Self.credentialHeaders { next.setValue(nil, forHTTPHeaderField: header) }
        }
        return next
    }

    /// Headers that carry credentials and must never reach another origin.
    static let credentialHeaders = ["Authorization", "X-Tarle-Admin-Token"]

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        func origin(_ url: URL) -> (String?, String?, Int?) {
            let scheme = url.scheme?.lowercased()
            let port = url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : nil)
            return (scheme, url.host()?.lowercased(), port)
        }
        return origin(a) == origin(b)
    }

    // MARK: Body

    private func limit(for response: HTTPURLResponse) -> Int {
        (200..<300).contains(response.statusCode) ? maxBytes : HTTPError.maxErrorBodyBytes
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse
    ) async -> URLSession.ResponseDisposition {
        guard let http = response as? HTTPURLResponse else { return .allow }
        return state.withLock { state in
            state.response = http
            if (200..<300).contains(http.statusCode), http.expectedContentLength > Int64(maxBytes) {
                state.overflow = true
                state.cancelledByUs = true
                return .cancel
            }
            return .allow
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let cancel = state.withLock { state -> Bool in
            guard let response = state.response, !state.cancelledByUs else { return false }
            let limit = limit(for: response)
            let room = limit - state.body.count
            state.body.append(data.prefix(room))
            guard data.count > room else { return false }
            state.cancelledByUs = true
            // Success bodies over the limit are an error; error bodies are just truncated.
            state.overflow = (200..<300).contains(response.statusCode)
            return true
        }
        if cancel { dataTask.cancel() }
    }
}
