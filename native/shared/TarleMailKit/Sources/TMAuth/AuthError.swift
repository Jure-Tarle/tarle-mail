import Foundation
import TMNetworking

public enum AuthError: Error, Equatable, Sendable {
    /// The typed server address is not a usable host.
    case invalidServerAddress
    /// A key or password would be sent over plain http (debug builds exempt loopback hosts).
    case insecureServer
    /// 401 on the password step (or on an app password).
    case invalidCredentials
    /// 401 on the code step: the TOTP or recovery code was wrong.
    case codeMismatch
    /// 401 on the code step: the challenge token is expired or used; start again with the password.
    case challengeExpired
    /// 403 "Account disabled".
    case accountDisabled
    /// 403: the account needs a passkey, so the device login cannot work. Offer the app password path.
    case passkeyOnly
    /// 403 on a session probe: the app password lacks the `jmap` scope.
    case missingJmapScope
    case rateLimited(retryAfter: Duration?)
    /// 400 or 413: the server did not accept the request shape.
    case invalidRequest
    /// 5xx.
    case server(status: Int)
    /// Any other status (for example a 3xx from an access proxy or an HTML 403).
    case unexpectedResponse(status: Int)
    /// 2xx, but the body is not what the contract says.
    case malformedResponse
    case responseTooLarge
    case transport(URLError.Code)
}

extension AuthError {
    /// Statuses that mean the same on every sign-in route. 401 and 403 are route specific.
    static func common(_ response: HTTPResponse) -> AuthError {
        switch response.status {
        case 429: .rateLimited(retryAfter: response.retryAfter)
        case 400, 413: .invalidRequest
        case 500...: .server(status: response.status)
        default: .unexpectedResponse(status: response.status)
        }
    }
}
