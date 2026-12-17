import Foundation
import TMModel
import TMNetworking

public enum DeviceLoginResult: Equatable, Sendable {
    case signedIn(AccountCredential)
    /// The account has a second factor: finish with ``DeviceLogin/complete(challengeToken:code:deviceName:scopes:)``.
    case mfaRequired(challengeToken: String)
}

/// Two-step device sign-in against `POST /api/auth/device` (`src/app/api/auth/device/route.ts`).
/// The password only travels in the request body; the result holds the key and metadata.
public struct DeviceLogin: Sendable {
    /// Non-admin scopes the apps ask for. The server grants the subset it allows (`drive` only with Drive on).
    public static let defaultScopes = ["mail:extras", "settings", "contacts", "drive", "agent"]

    private let serverURL: URL
    private let transport: any AuthTransport

    /// `serverURL` is the origin from ``ServerDiscovery/discover(_:)``.
    public init(serverURL: URL, transport: any AuthTransport = URLSessionAuthTransport()) {
        self.serverURL = serverURL
        self.transport = transport
    }

    public func begin(
        email: String, password: String, deviceName: String, scopes: [String] = DeviceLogin.defaultScopes
    ) async throws -> DeviceLoginResult {
        struct Body: Encodable { var email, password, deviceName: String; var scopes: [String] }
        return try await post(Body(email: email, password: password, deviceName: deviceName, scopes: scopes), step: .password)
    }

    /// Second step. The server does not keep the scopes with the challenge, so they are sent again.
    public func complete(
        challengeToken: String, code: String, deviceName: String, scopes: [String] = DeviceLogin.defaultScopes
    ) async throws -> DeviceLoginResult {
        struct Body: Encodable { var challengeToken, code, deviceName: String; var scopes: [String] }
        return try await post(Body(challengeToken: challengeToken, code: code, deviceName: deviceName, scopes: scopes), step: .code)
    }

    private enum Step { case password, code }

    private func post(_ body: some Encodable, step: Step) async throws -> DeviceLoginResult {
        try TransportSecurity.require(serverURL)
        let request = try HTTPRequest.json(.post, url: serverURL.appending(path: "api/auth/device"), body: body)
        let response = try await transport.send(request)
        switch response.status {
        case 200..<300: return try Self.parseSuccess(response, step: step)
        case 401: throw Self.unauthorized(response, step: step)
        case 403: throw Self.forbidden(response)
        default: throw AuthError.common(response)
        }
    }

    private static func unauthorized(_ response: HTTPResponse, step: Step) -> AuthError {
        let message = response.errorMessage
        if message.contains("did not match") { return .codeMismatch }
        if message.contains("expired") { return .challengeExpired }
        return step == .code ? .challengeExpired : .invalidCredentials
    }

    private static func forbidden(_ response: HTTPResponse) -> AuthError {
        let message = response.errorMessage
        if message.contains("passkey") { return .passkeyOnly }
        if message.contains("disabled") { return .accountDisabled }
        return .unexpectedResponse(status: 403)
    }

    private struct Success: Decodable {
        var key: String?
        var keyId: String?
        var email: String?
        var scopes: [String]?
        var sessionUrl: String?
        var mfaRequired: Bool?
        var challengeToken: String?
    }

    private static func parseSuccess(_ response: HTTPResponse, step: Step) throws -> DeviceLoginResult {
        guard let body = try? JSONCoding.decoder().decode(Success.self, from: response.body) else {
            throw AuthError.malformedResponse
        }
        if body.mfaRequired == true {
            guard step == .password, let token = body.challengeToken else { throw AuthError.malformedResponse }
            return .mfaRequired(challengeToken: token)
        }
        guard let key = body.key, let keyId = body.keyId, let email = body.email,
              let sessionUrl = body.sessionUrl.flatMap(URL.init(string:)), sessionUrl.host() != nil
        else { throw AuthError.malformedResponse }
        // The key is about to be used against this URL.
        try TransportSecurity.require(sessionUrl)
        return .signedIn(AccountCredential(
            key: key, keyId: keyId, keyKind: .device, email: email,
            scopes: Set(body.scopes ?? ["jmap"]), sessionURL: sessionUrl))
    }
}
