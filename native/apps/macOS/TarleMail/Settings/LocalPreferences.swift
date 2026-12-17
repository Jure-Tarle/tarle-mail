import SwiftUI
import TMFeatures

/// The settings that stay on this Mac (plans/01 M6.7): when opening marks a message read, the lines of preview, how
/// conversations open and the format a new message starts in. The settings of the server are not here.
enum LocalPreference {
    static let markReadKey = "reader.markRead"
    static let previewLinesKey = "list.previewLines"
    static let expandsAllKey = "reader.expandsAll"
    static let composeFormatKey = "compose.format"

    static func markRead(_ defaults: UserDefaults = .standard) -> MarkReadSetting {
        defaults.string(forKey: markReadKey).flatMap(MarkReadSetting.init(rawValue:)) ?? .afterOneSecond
    }

    static func composeFormat(_ defaults: UserDefaults = .standard) -> ComposeFormatSetting {
        defaults.string(forKey: composeFormatKey).flatMap(ComposeFormatSetting.init(rawValue:)) ?? .rich
    }
}

enum MarkReadSetting: String, CaseIterable, Identifiable {
    case immediately, afterOneSecond, afterFiveSeconds, never

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .immediately: "Immediately"
        case .afterOneSecond: "After 1 second"
        case .afterFiveSeconds: "After 5 seconds"
        case .never: "Never"
        }
    }

    var policy: MarkReadPolicy {
        switch self {
        case .immediately: .immediately
        case .afterOneSecond: .after(.seconds(1))
        case .afterFiveSeconds: .after(.seconds(5))
        case .never: .never
        }
    }
}

enum ComposeFormatSetting: String, CaseIterable, Identifiable {
    case rich, plain

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .rich: "Rich text"
        case .plain: "Plain text"
        }
    }
}
