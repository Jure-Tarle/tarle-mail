import Foundation
import Observation
import SwiftUI
import TMStore

/// How much mail stays on this device and when attachments are fetched ahead (plans/02 I7.1). The defaults are the
/// iPhone's: 30 days or 2,000 mails per folder, smaller than the Mac's. Older mail stays on the server.
@MainActor
@Observable
final class StoragePreferences {
    /// When attachments are downloaded before the user opens the message.
    enum AttachmentPrefetch: String, CaseIterable, Identifiable {
        case off, wifiOnly, always

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .off: "Never"
            case .wifiOnly: "On Wi-Fi Only"
            case .always: "Wi-Fi and Cellular"
            }
        }

        /// Whether a download may start on a connection of this kind. Constrained paths (Low Data Mode) never prefetch.
        func allows(_ connection: Connection) -> Bool {
            switch self {
            case .off: false
            case .wifiOnly: connection == .wifi
            case .always: connection != .none
            }
        }
    }

    enum Connection: Equatable {
        case none, wifi, cellular
    }

    static let dayChoices = [7, 14, 30, 90, 365]
    static let countChoices = [500, 1_000, 2_000, 5_000]

    private enum Key {
        static let keepDays = "tm.storage.keepDays"
        static let maxCount = "tm.storage.maxCount"
        static let prefetch = "tm.storage.prefetch"
    }

    var keepDays: Int {
        didSet { defaults.set(keepDays, forKey: Key.keepDays) }
    }
    /// The newest mails kept per folder.
    var maxCount: Int {
        didSet { defaults.set(maxCount, forKey: Key.maxCount) }
    }
    var prefetch: AttachmentPrefetch {
        didSet { defaults.set(prefetch.rawValue, forKey: Key.prefetch) }
    }

    var policy: RetentionPolicy { RetentionPolicy(keepDays: keepDays, maxCount: maxCount) }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        keepDays = Self.value(defaults, Key.keepDays, fallback: RetentionPolicy.iOS.keepDays, choices: Self.dayChoices)
        maxCount = Self.value(defaults, Key.maxCount, fallback: RetentionPolicy.iOS.maxCount, choices: Self.countChoices)
        prefetch = defaults.string(forKey: Key.prefetch).flatMap(AttachmentPrefetch.init(rawValue:)) ?? .wifiOnly
    }

    /// A stored value that is no longer one of the offered choices falls back to the default.
    private static func value(_ defaults: UserDefaults, _ key: String, fallback: Int, choices: [Int]) -> Int {
        let stored = defaults.integer(forKey: key)
        return choices.contains(stored) ? stored : fallback
    }
}
