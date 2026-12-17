import Foundation
import TMModel
import TMNetworking

/// `GET /api/v1/me`: the account as the server sees it now (docs/native-api.md).
public struct MeProfile: Equatable, Sendable, Decodable {
    public struct AttachmentPolicy: Equatable, Sendable, Decodable {
        public var maxMb: Int
        public var cloudThresholdBytes: Int
    }

    public var id: String
    public var email: String
    public var name: String?
    public var role: UserRole
    public var isPrimaryAdmin: Bool
    public var canManageUsers: Bool
    public var canManageDomains: Bool
    public var driveEnabled: Bool
    public var requireSecondFactor: Bool
    public var totpEnabled: Bool
    public var timeZone: String?
    public var scopes: Set<String>
    public var keyKind: KeyKind
    public var attachmentPolicy: AttachmentPolicy
    public var mailboxes: [AccessibleMailbox]
    /// `local@host` address per mailbox id (``AccessibleMailbox`` has no address field).
    public var mailboxAddresses: [String: String]

    private enum CodingKeys: String, CodingKey {
        case id, email, name, role, isPrimaryAdmin, canManageUsers, canManageDomains, driveEnabled
        case requireSecondFactor, totpEnabled, timeZone, scopes, keyKind, attachmentPolicy, mailboxes
    }

    private struct MailboxAddress: Decodable {
        var id: String
        var address: String
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        email = try container.decode(String.self, forKey: .email)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        role = try container.decode(UserRole.self, forKey: .role)
        isPrimaryAdmin = try container.decode(Bool.self, forKey: .isPrimaryAdmin)
        canManageUsers = try container.decode(Bool.self, forKey: .canManageUsers)
        canManageDomains = try container.decode(Bool.self, forKey: .canManageDomains)
        driveEnabled = try container.decode(Bool.self, forKey: .driveEnabled)
        requireSecondFactor = try container.decode(Bool.self, forKey: .requireSecondFactor)
        totpEnabled = try container.decode(Bool.self, forKey: .totpEnabled)
        timeZone = try container.decodeIfPresent(String.self, forKey: .timeZone)
        scopes = Set(try container.decode([String].self, forKey: .scopes))
        keyKind = try container.decode(KeyKind.self, forKey: .keyKind)
        attachmentPolicy = try container.decode(AttachmentPolicy.self, forKey: .attachmentPolicy)
        mailboxes = try container.decode([AccessibleMailbox].self, forKey: .mailboxes)
        let addresses = try container.decode([MailboxAddress].self, forKey: .mailboxes)
        mailboxAddresses = Dictionary(addresses.map { ($0.id, $0.address) }) { _, last in last }
    }
}

public struct MeClient: Sendable {
    private let client: any HTTPClient

    public init(client: any HTTPClient) {
        self.client = client
    }

    /// Throws ``HTTPError`` (401 when the key is revoked, `.decoding` for a key kind the apps do not support).
    public func fetch(using credential: AccountCredential) async throws -> MeProfile {
        let request = HTTPRequest(
            url: credential.serverURL.appending(path: "api/v1/me"),
            headers: ["Accept": "application/json"], credential: credential.bearer)
        return try await client.send(request, as: MeProfile.self)
    }
}
