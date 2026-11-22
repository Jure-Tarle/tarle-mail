import Foundation

/// What the apps do not offer natively: secrets, irreversible or very large operations stay in the web administration
/// and the apps link there (plans/01 M9, plans/02 I9). The paths are the web app's administration pages.
public enum WebOnlyAction: String, CaseIterable, Hashable, Sendable {
    /// Resend key, AWS keys, SMTP login.
    case providerCredentials
    case brandingEdit
    case backupRestore
    case backupDownload
    case primaryTransfer
    case adminAPIKeys
    /// The web administration itself: an account without TOTP or a passkey-only account cannot unlock natively.
    case administration

    public var path: [String] {
        switch self {
        case .providerCredentials: ["admin", "providers"]
        case .brandingEdit: ["admin", "branding"]
        case .backupRestore, .backupDownload: ["admin", "backups"]
        case .primaryTransfer: ["admin", "users"]
        case .adminAPIKeys: ["admin", "api-keys"]
        case .administration: ["admin"]
        }
    }

    /// `<server>/admin/...`
    public func url(server: URL) -> URL {
        path.reduce(server) { $0.appending(component: $1) }
    }
}
