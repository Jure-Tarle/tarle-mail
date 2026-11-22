import Foundation
import TMFeatures

/// The last searches, kept in the user defaults of the app (plans/01 M4.3).
struct UserDefaultsRecentSearchStore: RecentSearchStore {
    nonisolated(unsafe) private let defaults: UserDefaults
    let key: String

    init(defaults: UserDefaults = .standard, key: String = "search.recents") {
        self.defaults = defaults
        self.key = key
    }

    func load() -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    func save(_ searches: [String]) {
        defaults.set(searches, forKey: key)
    }
}

enum RecentSearches {
    /// The UI tests start every run without recent searches and leave the defaults of the Mac alone.
    static func makeStore() -> any RecentSearchStore {
        #if DEBUG
        if UITesting.isActive { return InMemoryRecentSearchStore() }
        #endif
        return UserDefaultsRecentSearchStore()
    }
}
