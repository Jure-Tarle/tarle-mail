import Testing
@testable import TarleMail

/// On the iPhone, opening a message marks it read at once, like Apple Mail: a quick look counts as read. A choice the
/// user made stays.
@MainActor
@Suite("Mark read preference")
struct MarkReadPreferenceTests {
    @Test func opensAsReadAtOnceByDefault() {
        let preferences = LocalPreferences(defaults: isolatedDefaults())
        #expect(preferences.markRead == .immediately)
    }

    @Test func aChosenDelayStaysAfterARestart() {
        let defaults = isolatedDefaults()
        LocalPreferences(defaults: defaults).markRead = .afterFiveSeconds
        #expect(LocalPreferences(defaults: defaults).markRead == .afterFiveSeconds)
    }
}
