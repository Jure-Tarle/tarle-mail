import Foundation
import TMFeatures

/// Recent searches of one account in `UserDefaults`. Search terms are not secrets, but they stay per account.
struct DefaultsRecentSearchStore: RecentSearchStore {
    let key: String

    func load() -> [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    func save(_ searches: [String]) {
        UserDefaults.standard.set(searches, forKey: key)
    }
}
