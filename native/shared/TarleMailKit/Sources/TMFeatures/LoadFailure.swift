import Foundation
import TMJMAP
import TMNetworking
import TMServerAPI
import TMSync

/// Why a load or an action failed, in the terms the UI shows: a state of its own for offline, 401 and 403
/// (plans/03 section 5, rule 4), a message for everything else.
public enum LoadFailure: Error, Equatable, Sendable {
    case offline
    /// 401: the key was revoked; the account needs a new sign-in.
    case unauthorized
    /// 403 or a local rights check: the account may not do this.
    case forbidden
    case notFound
    case failed(String)

    public init(_ error: any Error) {
        switch error {
        case let failure as LoadFailure:
            self = failure
        case let error as OutboxError:
            switch error {
            case .notPermitted: self = .forbidden
            case .unknownIdentity: self = .failed(String(localized: "The sender identity is not available."))
            }
        case let error as APIError:
            switch error {
            case .unauthorized: self = .unauthorized
            case .forbidden: self = .forbidden
            case .notFound: self = .notFound
            case .badRequest(let message), .conflict(let message, _): self = .failed(message ?? String(localized: "The server rejected the request."))
            case .other(let http): self = Self(http)
            }
        case HTTPError.notFound, JMAPError.http(.notFound):
            self = .notFound
        default:
            self.init(SyncFailure(error))
        }
    }

    init(_ failure: SyncFailure) {
        switch failure {
        case .offline: self = .offline
        case .unauthorized: self = .unauthorized
        case .forbidden: self = .forbidden
        case .transient(let message, _), .rejected(let message): self = .failed(message)
        }
    }
}
