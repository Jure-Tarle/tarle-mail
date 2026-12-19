import Foundation
import Testing
@testable import TarleMail

/// One swipe action per side: a menu of three made a long swipe stop halfway and mark the message read or unread
/// instead. By default a swipe to the right marks read or unread and a swipe to the left deletes; a choice stays.
@MainActor
@Suite("Swipe preference")
struct SwipePreferenceTests {
    @Test func swipeRightMarksReadAndSwipeLeftDeletesByDefault() {
        let preferences = LocalPreferences(defaults: isolatedDefaults())
        #expect(preferences.leadingSwipe == .toggleRead)
        #expect(preferences.trailingSwipe == .delete)
    }

    @Test func aChosenActionStaysAfterARestart() {
        let defaults = isolatedDefaults()
        let preferences = LocalPreferences(defaults: defaults)
        preferences.leadingSwipe = .archive
        preferences.trailingSwipe = .none
        let restarted = LocalPreferences(defaults: defaults)
        #expect(restarted.leadingSwipe == .archive)
        #expect(restarted.trailingSwipe == .none)
    }

    @Test func theEarlierMenusOfSeveralActionsGiveWayToTheNewDefaults() {
        let defaults = isolatedDefaults()
        defaults.set(["archive", "snooze"], forKey: "tm.pref.swipe.leading")
        defaults.set(["toggleRead", "toggleFlag", "delete"], forKey: "tm.pref.swipe.trailing")
        defaults.set("several", forKey: "tm.pref.swipe.layout")
        let preferences = LocalPreferences(defaults: defaults)
        #expect(preferences.leadingSwipe == .toggleRead)
        #expect(preferences.trailingSwipe == .delete)
        #expect(defaults.object(forKey: "tm.pref.swipe.leading") == nil)
        #expect(defaults.object(forKey: "tm.pref.swipe.layout") == nil)
    }

    @Test func resetBringsBackTheDefaults() {
        let preferences = LocalPreferences(defaults: isolatedDefaults())
        preferences.leadingSwipe = .snooze
        preferences.trailingSwipe = .archive
        preferences.resetSwipes()
        #expect(preferences.leadingSwipe == .toggleRead)
        #expect(preferences.trailingSwipe == .delete)
    }
}
