import Foundation
import TMModel
import TMNetworking

/// Sign-in with an app password created in the web app: the way for accounts that only have passkeys.
/// Validates the key with `GET /jmap/session`. The result is a `legacy` key with the single scope `jmap`.
public struct AppPasswordLogin: Sendable {
    public enum Authorization: Sendable, Equatable {
        /// `Authorization: Basic base64(email:key)`.
        case basic(email: String)
        /// `Authorization: Bearer key`.
        case bearer
    }

    private let serverURL: URL
    private let transport: any AuthTransport

    public init(serverURL: URL, transport: any AuthTransport = URLSessionAuthTransport()) {
        self.serverURL = serverURL
        self.transport = transport
    }

    public func validate(appPassword: String, authorization: Authorization = .bearer) async throws -> AccountCredential {
        try TransportSecurity.require(serverURL)
        let sessionURL = serverURL.appending(path: "jmap/session")
        let header: String
        switch authorization {
        case .bearer: header = "Bearer \(appPassword)"
        case .basic(let email): header = "Basic " + Data("\(email):\(appPassword)".utf8).base64EncodedString()
        }
        let response = try await transport.send(
            HTTPRequest(url: sessionURL, headers: ["Accept": "application/json", "Authorization": header]))
        switch response.status {
        case 200..<300:
            struct Session: Decodable { var username: String }
            guard let session = try? JSONCoding.decoder().decode(Session.self, from: response.body) else {
                throw AuthError.malformedResponse
            }
            return AccountCredential(
                key: appPassword, keyId: nil, keyKind: .legacy, email: session.username,
                scopes: ["jmap"], sessionURL: sessionURL)
        case 401: throw AuthError.invalidCredentials
        case 403: throw AuthError.missingJmapScope
        default: throw AuthError.common(response)
        }
    }
}
