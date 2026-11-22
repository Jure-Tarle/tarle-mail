import Foundation
import TMModel

/// `GET /api/v1/me` (scope `jmap`).
public struct MeAPI: Sendable {
    let client: ServerAPIClient

    public func profile() async throws -> MeProfile {
        try await client.get(["api", "v1", "me"])
    }
}

public struct MeProfile: Hashable, Codable, Sendable {
    public enum KeyKind: String, Hashable, Codable, Sendable {
        case device
        case legacy
        case mcp
    }

    public struct AttachmentPolicy: Hashable, Codable, Sendable {
        public var maxMb: Int
        public var cloudThresholdBytes: Int
    }

    public struct Mailbox: Hashable, Codable, Sendable, Identifiable {
        public var id: String
        public var address: String
        public var displayName: String?
        public var type: MailboxType
        public var permission: MailboxPermission
        public var isPrimary: Bool
    }

    public var id: String
    public var email: String
    public var name: String
    public var role: UserRole
    public var isPrimaryAdmin: Bool
    public var canManageUsers: Bool
    public var canManageDomains: Bool
    public var driveEnabled: Bool
    public var requireSecondFactor: Bool
    public var totpEnabled: Bool
    public var timeZone: String?
    public var scopes: [String]
    public var keyKind: KeyKind
    public var attachmentPolicy: AttachmentPolicy
    public var mailboxes: [Mailbox]
}
