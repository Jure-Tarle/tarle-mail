import Foundation
import TMNetworking

public enum PushEnvironment: String, Codable, Sendable, Equatable {
    /// Debug builds.
    case sandbox
    /// Release builds.
    case production
}

/// What `PUT /api/mobile/push` is told about this device.
public struct PushRegistration: Sendable, Equatable {
    /// The APNs device token as hex (32 to 200 characters).
    public var token: String
    public var environment: PushEnvironment
    /// The app's bundle identifier.
    public var topic: String
    /// ``PushPrivateKey/publicKeyBase64``; nil registers content-free pushes.
    public var publicKey: String?
    public var previews: Bool
    /// The app's id for the account, echoed back as `mf.accountId`.
    public var accountRef: String?

    public init(token: String, environment: PushEnvironment, topic: String, publicKey: String?, previews: Bool, accountRef: String?) {
        self.token = token
        self.environment = environment
        self.topic = topic
        self.publicKey = publicKey
        self.previews = previews
        self.accountRef = accountRef
    }

    /// Lowercase hex of the raw token `Data` from `didRegisterForRemoteNotificationsWithDeviceToken`.
    public static func hexToken(from deviceToken: Data) -> String {
        deviceToken.map { String(format: "%02x", $0) }.joined()
    }
}

public struct PushRegistrationResult: Decodable, Sendable, Equatable {
    public let ok: Bool
    /// False when the server has no APNs secrets: the app must not show push as "On".
    public let deliverable: Bool
}

/// `PUT` and `DELETE /api/mobile/push`, authenticated with the account's device key (scope `jmap`).
public struct PushRegistrationClient: Sendable {
    private let endpoint: URL
    private let credential: Credential
    private let http: any HTTPClient

    public init(baseURL: URL, credential: Credential, http: any HTTPClient) {
        self.endpoint = baseURL.appending(path: "api/mobile/push")
        self.credential = credential
        self.http = http
    }

    /// The wire body, field names as in the server's `registrationSchema`.
    struct Body: Encodable, Equatable {
        let platform = "apns"
        let token: String
        let environment: PushEnvironment
        let topic: String
        let publicKey: String?
        let previews: Bool
        let accountRef: String?

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(platform, forKey: .platform)
            try container.encode(token, forKey: .token)
            try container.encode(environment, forKey: .environment)
            try container.encode(topic, forKey: .topic)
            try container.encode(publicKey, forKey: .publicKey)
            try container.encode(previews, forKey: .previews)
            try container.encodeIfPresent(accountRef, forKey: .accountRef)
        }

        enum CodingKeys: String, CodingKey { case platform, token, environment, topic, publicKey, previews, accountRef }
    }

    static func validate(_ registration: PushRegistration) throws(PushError) {
        let token = registration.token
        guard (32...200).contains(token.utf8.count), token.utf8.allSatisfy(\.isASCIIHexDigit) else { throw .invalidDeviceToken }
        guard (3...200).contains(registration.topic.count) else { throw .invalidRegistration(field: "topic") }
        if let ref = registration.accountRef, !(1...100).contains(ref.count) { throw .invalidRegistration(field: "accountRef") }
        if let key = registration.publicKey {
            guard let bytes = Base64Decoding.decode(key), bytes.count == 65, bytes[0] == 0x04 else {
                throw .invalidRegistration(field: "publicKey")
            }
        }
    }

    /// Throws ``PushError`` for invalid input before any request, otherwise ``HTTPError`` or `CancellationError`.
    public func register(_ registration: PushRegistration) async throws -> PushRegistrationResult {
        try Self.validate(registration)
        let body = Body(
            token: registration.token, environment: registration.environment, topic: registration.topic,
            publicKey: registration.publicKey, previews: registration.previews, accountRef: registration.accountRef
        )
        let request = try HTTPRequest.json(.put, url: endpoint, body: body, credential: credential)
        return try await http.send(request, as: PushRegistrationResult.self)
    }

    /// Removes this device key's registration on the server.
    public func unregister() async throws {
        let request = HTTPRequest(method: .delete, url: endpoint, headers: ["Accept": "application/json"], credential: credential)
        _ = try await http.send(request)
    }
}

private extension UInt8 {
    var isASCIIHexDigit: Bool {
        (0x30...0x39).contains(self) || (0x41...0x46).contains(self) || (0x61...0x66).contains(self)
    }
}
