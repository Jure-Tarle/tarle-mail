import Foundation
import TMJMAP
import TMNetworking

/// State machine of one account's sync: `idle → syncing → upToDate | offline | authFailed | error`.
public enum SyncStatus: Sendable, Equatable {
    case idle
    case syncing
    case upToDate(Date)
    /// No connection; the cache stays usable.
    case offline
    /// The key was rejected (401). Sync stops until the user signs in again.
    case authFailed
    case error(SyncFailure)
}

/// Why a pass failed, as far as the user or a retry needs to know.
public enum SyncFailure: Sendable, Equatable, Error {
    case offline
    case unauthorized
    /// 403 for the whole request: the key may not use JMAP. Retrying does not help.
    case forbidden
    /// Server trouble, rate limits, timeouts: retried with backoff. `retryAfter` comes from a 429.
    case transient(String, retryAfter: Duration?)
    /// The server rejected the request; retrying the same request does not help.
    case rejected(String)

    /// Maps what a ``MailService`` throws.
    public init(_ error: any Error) {
        switch error {
        case let error as SyncFailure:
            self = error
        case let error as JMAPError:
            self = Self(jmap: error)
        case let error as HTTPError:
            self = Self(jmap: .http(error))
        case let error as URLError:
            self = Self(jmap: .http(.transport(error.code)))
        default:
            self = .transient(String(describing: error), retryAfter: nil)
        }
    }

    private init(jmap error: JMAPError) {
        switch error {
        case .http(.unauthorized):
            self = .unauthorized
        case .http(.forbidden):
            self = .forbidden
        case .http(.transport(let code)) where Self.offlineCodes.contains(code):
            self = .offline
        case .http(.transport(let code)):
            self = .transient("transport \(code.rawValue)", retryAfter: nil)
        case .http(.rateLimited(let retryAfter)):
            self = .transient("rate limited", retryAfter: retryAfter)
        case .http(.server(let status, _)):
            self = .transient("HTTP \(status)", retryAfter: nil)
        case .method(let method) where [.serverFail, .serverUnavailable, .serverPartialFail].contains(method.type):
            self = .transient(method.type.rawValue, retryAfter: nil)
        case .method(let method):
            self = .rejected(method.description.map { "\(method.type.rawValue): \($0)" } ?? method.type.rawValue)
        default:
            self = .rejected(String(describing: error))
        }
    }

    /// Codes that mean there is no usable connection, as opposed to a slow or failing server.
    static let offlineCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
        .dataNotAllowed, .internationalRoamingOff, .callIsActive,
    ]

    /// True when the same request may succeed later without the user doing anything.
    public var isRetryable: Bool {
        switch self {
        case .offline, .transient: true
        case .unauthorized, .forbidden, .rejected: false
        }
    }
}

/// Reports reachability changes, for example backed by `NWPathMonitor` in the app.
public protocol NetworkMonitor: Sendable {
    /// Yields `true` when a usable path appears and `false` when it goes away.
    func reachability() -> AsyncStream<Bool>
}

/// Exponential backoff: `initial`, doubled per failure, capped at `maximum`.
public struct Backoff: Sendable, Equatable {
    public var initial: Duration
    public var maximum: Duration

    public init(initial: Duration = .seconds(2), maximum: Duration = .seconds(300)) {
        self.initial = initial
        self.maximum = maximum
    }

    /// Delay before retry number `attempt` (1 is the first retry).
    public func delay(attempt: Int) -> Duration {
        guard attempt > 1 else { return min(initial, maximum) }
        var delay = initial
        for _ in 1..<min(attempt, 32) where delay < maximum { delay *= 2 }
        return min(delay, maximum)
    }
}
