import Foundation
import TMNetworking
import TMServerAPI

/// Why an administration load or action failed, in the terms the UI shows. Like ``LoadFailure`` it names offline, 401
/// and 403 as states of their own, and adds what only the admin areas have: the token is gone (``relocked``), a typed
/// confirmation was wrong, other MX records would be shadowed, and the password or code of a step-up was refused.
public enum AdminFailure: Error, Equatable, Sendable {
    /// The admin token expired, was revoked or replaced: the unlock sheet comes up again. Nothing was done.
    case relocked
    case offline
    /// 401: the device key was revoked; the account needs a new sign-in.
    case unauthorized
    /// 403, or a local rights check (a delegated admin touching admins or roles).
    case forbidden
    case notFound
    /// 409 with the server's text, for example an address that is taken.
    case conflict(String?)
    /// 400 with the server's text.
    case rejected(String)
    /// The input was refused before anything was sent.
    case invalid(String)
    /// The name typed to confirm a destructive action does not match.
    case confirmationMismatch
    /// Other MX records exist; nothing changed. Ask the admin, then repeat with `replaceMx`.
    case mxConflict(MXConflictError)
    /// Password, code or rate limit of the unlock or a step-up.
    case session(AdminSessionError)
    case failed(String)

    public init(_ error: any Error) {
        switch error {
        case let failure as AdminFailure:
            self = failure
        case is AdminAccessError:
            self = .relocked
        case let conflict as MXConflictError:
            self = .mxConflict(conflict)
        case let error as AdminSessionError:
            if case .api(let api) = error { self.init(api) } else { self = .session(error) }
        case let error as APIError:
            switch error {
            case .unauthorized: self = .unauthorized
            case .forbidden: self = .forbidden
            case .notFound: self = .notFound
            case .badRequest(let message): self = .rejected(message ?? String(localized: "The server rejected the request."))
            case .conflict(let message, _): self = .conflict(message)
            case .other: self = Self(LoadFailure(error))
            }
        default:
            self = Self(LoadFailure(error))
        }
    }

    init(_ failure: LoadFailure) {
        switch failure {
        case .offline: self = .offline
        case .unauthorized: self = .unauthorized
        case .forbidden: self = .forbidden
        case .notFound: self = .notFound
        case .failed(let message): self = .failed(message)
        }
    }
}

/// Loading state of one admin list or detail.
public enum AdminLoadState: Equatable, Sendable {
    case idle
    case loading
    case loaded
    case failed(AdminFailure)
}

/// Whether an action may be offered. A disabled action stays visible with its reason (plans/01 M9).
public enum AdminActionAvailability: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// Only the primary administrator changes admins, roles and administration rights.
        case needsPrimaryAdmin
        /// A delegated admin cannot touch admin accounts.
        case adminAccount
        case ownAccount
        case primaryAdminAccount
        case deletedAccount
        /// The account has no password; use a recovery link.
        case passkeyOnly
        case notEditable
    }

    case available
    case disabled(Reason)

    public var isAvailable: Bool { self == .available }
}
