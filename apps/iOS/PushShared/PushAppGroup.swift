import Foundation

/// The app group the app and the Notification Service Extension share: the preview setting, the dedupe list and (with
/// a team) the push key's keychain group. An unsigned build has no group; both sides then fall back to their own defaults.
enum PushAppGroup {
    /// `group.<bundle prefix>`: `com.tarle.mail.ios` and `com.tarle.mail.ios.notification` both give `group.com.tarle.mail`.
    static var identifier: String? {
        guard let identifier = Bundle.main.bundleIdentifier else { return nil }
        let prefix = identifier.replacing(/\.ios(\.notification)?$/, with: "")
        return prefix == identifier ? nil : "group." + prefix
    }

    static var defaults: UserDefaults {
        identifier.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    /// The keychain access group of the push key, from the `TMKeychainAccessGroup` entry of the Info.plist
    /// (`$(AppIdentifierPrefix)<bundle prefix>.shared`). nil while the build setting is unresolved or empty.
    static var keychainAccessGroup: String? {
        let value = Bundle.main.object(forInfoDictionaryKey: "TMKeychainAccessGroup") as? String
        guard let value, !value.isEmpty, !value.contains("$(") else { return nil }
        return value
    }

    /// Where the preview switch lives, readable by the extension.
    static let previewsKey = "tm.notif.previews"

    static func showsPreviews(in defaults: UserDefaults = PushAppGroup.defaults) -> Bool {
        defaults.object(forKey: previewsKey) as? Bool ?? true
    }
}
