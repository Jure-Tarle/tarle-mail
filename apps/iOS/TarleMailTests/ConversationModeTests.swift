import Testing
@testable import TarleMail

/// The list's conversation mode is a setting of this device: off at first, and kept after a restart.
@MainActor
@Suite("Conversation mode")
struct ConversationModeTests {
    @Test func isOffByDefaultAndStaysAfterARestart() {
        let defaults = isolatedDefaults()
        let preferences = LocalPreferences(defaults: defaults)
        #expect(!preferences.showsConversations)
        preferences.showsConversations = true
        #expect(LocalPreferences(defaults: defaults).showsConversations)
        preferences.showsConversations = false
        #expect(!LocalPreferences(defaults: defaults).showsConversations)
    }
}
