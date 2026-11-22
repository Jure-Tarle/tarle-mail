import Foundation
import Synchronization

/// Per-request redirect policy: never send `Authorization` to another origin, never leave https.
final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    private let refused = Mutex(false)

    var didRefuse: Bool { refused.withLock { $0 } }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let from = task.currentRequest?.url, let to = request.url,
              let toScheme = to.scheme?.lowercased(), ["http", "https"].contains(toScheme),
              !(from.scheme?.lowercased() == "https" && toScheme != "https")
        else {
            refused.withLock { $0 = true }
            return nil
        }
        var next = request
        if Self.sameOrigin(from, to) {
            if next.value(forHTTPHeaderField: "Authorization") == nil,
               let auth = task.currentRequest?.value(forHTTPHeaderField: "Authorization") {
                next.setValue(auth, forHTTPHeaderField: "Authorization")
            }
        } else {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        return next
    }

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        func origin(_ url: URL) -> (String?, String?, Int?) {
            let scheme = url.scheme?.lowercased()
            let port = url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : nil)
            return (scheme, url.host()?.lowercased(), port)
        }
        return origin(a) == origin(b)
    }
}
