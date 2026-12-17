import Foundation

/// B2 routes `/api/v1/me/admin-session` and `/api/v1/me/step-up` (docs/native-api-b2.md). Scope `jmap`, device key only.
extension MeAPI {
    private static let adminSessionPath = ["api", "v1", "me", "admin-session"]

    /// Trades password and a TOTP or recovery code for a 12-hour admin token bound to the calling device key. The code is
    /// required even when the account's second step is off. A new sign-in revokes the key's previous token. Not retried.
    /// Failures with a reason the user can act on are ``AdminSessionError``.
    public func startAdminSession(password: String, code: String) async throws -> AdminSession {
        do {
            return try await client.send(
                .post, Self.adminSessionPath, body: AdminSessionRequest(password: password, code: code))
        } catch let error as APIError {
            throw AdminSessionError(error)
        }
    }

    /// Revokes `token`, or every live token of the calling key when it is nil. Always succeeds for a valid key.
    public func endAdminSession(token: String? = nil) async throws {
        let headers = token.map { ["X-Tarle-Admin-Token": $0] } ?? [:]
        _ = try await client.perform(.delete, Self.adminSessionPath, headers: headers)
    }

    /// Re-authenticates for one named change to the account `targetUserID` and returns a single-use token, valid for
    /// 10 minutes, that the account routes spend (`AdminUsersAPI.updateAccount`, `AdminUsersAPI.recoveryLink`).
    /// Needs a live admin token (`AdminAccessError.tokenExpiredOrMissing` otherwise) and the `admin:users` scope.
    /// `code` is required when the account's second step is on. Not retried.
    public func stepUp(
        password: String, code: String? = nil, action: StepUpAction, targetUserID: String
    ) async throws -> String {
        do {
            let result: StepUpResult = try await client.adminSend(
                .post, ["api", "v1", "me", "step-up"],
                body: StepUpRequest(password: password, code: code, action: action, targetUserId: targetUserID))
            return result.stepUpToken
        } catch let error as APIError {
            throw AdminSessionError(error)
        }
    }
}

/// The two admin changes that need a step-up proof natively.
public enum StepUpAction: String, Hashable, Codable, Sendable {
    case passwordReset = "admin.password_reset"
    case recoveryLink = "admin.recovery_link"
}

public enum AdminScope: String, Hashable, Codable, Sendable {
    case users = "admin:users"
    case domains = "admin:domains"
    case system = "admin:system"
}

/// The answer of `POST /api/v1/me/admin-session`: the token and what it entitles the account to.
public struct AdminSession: Hashable, Decodable, Sendable {
    public var token: String
    /// `admin:users`, `admin:domains` and `admin:system`, as far as the role has them.
    public var scopes: [String]
    public var expiresAt: Date

    public init(token: String, scopes: [String], expiresAt: Date) {
        self.token = token
        self.scopes = scopes
        self.expiresAt = expiresAt
    }

    private enum CodingKeys: String, CodingKey {
        case token = "adminToken"
        case scopes, expiresAt
    }

    public func allows(_ scope: AdminScope) -> Bool {
        scopes.contains(scope.rawValue)
    }

    public func isExpired(at date: Date = .now) -> Bool {
        expiresAt <= date
    }
}

/// Why `startAdminSession` or `stepUp` was refused. The server's `{ "error" }` text is the reason code.
public enum AdminSessionError: Error, Equatable, Sendable {
    /// 403: the admin has no TOTP; no native admin access until it is set up in the web app.
    case totpRequired
    /// 403: the account has no password; use the web administration.
    case passkeyOnly
    /// 403: the key is an app password or API key, not a device key.
    case deviceKeyRequired
    /// 403: the account is not an admin.
    case adminRequired
    /// 403: an admin without user, domain or system rights.
    case noAdminScopes
    /// 401: wrong TOTP or recovery code.
    case codeMismatch
    /// 401 (no `code` sent) or 409 (the security state changed while issuing): ask for the second factor.
    case verificationRequired
    /// 400: wrong password.
    case passwordIncorrect
    /// 429: login rate limit.
    case rateLimited(retryAfter: Duration?)
    /// 400 `invalid_request`: the body did not parse, or the action is not allowed natively.
    case invalidRequest
    /// Anything else (401 for a revoked key, 5xx, transport).
    case api(APIError)

    init(_ error: APIError) {
        switch error {
        case .other(.rateLimited(let retryAfter)):
            self = .rateLimited(retryAfter: retryAfter)
        default:
            switch error.serverMessage {
            case "totp_required": self = .totpRequired
            case "passkey_only": self = .passkeyOnly
            case "device_key_required": self = .deviceKeyRequired
            case "admin_required": self = .adminRequired
            case "no_admin_scopes": self = .noAdminScopes
            case "code_mismatch": self = .codeMismatch
            case "verification_required": self = .verificationRequired
            case "password_incorrect": self = .passwordIncorrect
            case "rate_limited": self = .rateLimited(retryAfter: nil)
            case "invalid_request": self = .invalidRequest
            default: self = .api(error)
            }
        }
    }
}

private struct AdminSessionRequest: Encodable {
    let password: String
    let code: String
}

private struct StepUpRequest: Encodable {
    let password: String
    let code: String?
    let action: StepUpAction
    let targetUserId: String
}

private struct StepUpResult: Decodable {
    let stepUpToken: String
}
