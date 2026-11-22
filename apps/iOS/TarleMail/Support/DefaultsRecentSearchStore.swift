import Foundation
import TMFeatures

/// Recent searches of one account in `UserDefaults`. Search terms are not secrets, but they stay per account.
/// The UI tests keep them in their own suite, which the app empties at every test launch.
struct DefaultsRecentSearchStore: RecentSearchStore {
    let key: String

    private var defaults: UserDefaults {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiTesting"), let suite = UserDefaults(suiteName: "tm.uitesting") { return suite }
        #endif
        return .standard
    }

    func load() -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    func save(_ searches: [String]) {
        defaults.set(searches, forKey: key)
    }
}
