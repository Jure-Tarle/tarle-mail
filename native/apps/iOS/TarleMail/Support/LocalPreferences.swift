import Foundation
import Observation
import SwiftUI
import TMFeatures

/// The settings that stay on this device (plans/02 I6.7): when opening marks a message read, the preview lines, how
/// conversations open, the composer's default format and what the swipes do. The server-side settings are not here.
@MainActor
@Observable
final class LocalPreferences {
    enum MarkRead: String, CaseIterable, Identifiable {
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

    enum ComposeFormat: String, CaseIterable, Identifiable {
        case rich, plain

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .rich: "Rich text"
            case .plain: "Plain text"
            }
        }
    }

    /// What one swipe slot does. `snooze` needs the Tarle Mail extras; the list leaves it out without them.
    enum SwipeChoice: String, CaseIterable, Identifiable {
        case none, archive, toggleRead, toggleFlag, snooze, markSpam, delete, replyWithAI

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .none: "None"
            case .archive: "Archive"
            case .toggleRead: "Read or Unread"
            case .toggleFlag: "Flag"
            case .snooze: "Snooze"
            case .markSpam: "Move to Spam"
            case .delete: "Delete"
            case .replyWithAI: "Reply with AI"
            }
        }
    }

    private enum Key {
        static let markRead = "tm.pref.markRead"
        static let previewLines = "tm.pref.previewLines"
        static let expandsAll = "tm.pref.expandsAll"
        static let showsConversations = "tm.pref.showsConversations"
        static let composeFormat = "tm.pref.composeFormat"
        static let replyReminder = "tm.pref.replyReminder"
        static let leading = "tm.pref.swipe.right"
        static let trailing = "tm.pref.swipe.left"
        /// The keys of the earlier menus of several actions per side; their values are dropped, so everyone starts
        /// with the new defaults.
        static let retired = ["tm.pref.swipe.leading", "tm.pref.swipe.trailing", "tm.pref.swipe.layout"]
    }

    var markRead: MarkRead {
        didSet { defaults.set(markRead.rawValue, forKey: Key.markRead) }
    }
    /// 0 to 3 lines of the message text under the subject in the list.
    var previewLines: Int {
        didSet { defaults.set(previewLines, forKey: Key.previewLines) }
    }
    /// Open every message of a conversation, not only the opened and the newest one.
    var expandsAllMessages: Bool {
        didSet { defaults.set(expandsAllMessages, forKey: Key.expandsAll) }
    }
    /// The message lists show one row per conversation, with the size of the conversation (as View > Show Conversations on the Mac).
    var showsConversations: Bool {
        didSet { defaults.set(showsConversations, forKey: Key.showsConversations) }
    }
    var composeFormat: ComposeFormat {
        didSet { defaults.set(composeFormat.rawValue, forKey: Key.composeFormat) }
    }
    /// The reminder every new message starts with, when nobody replies (`mail:extras`).
    var replyReminder: ReplyReminder {
        didSet { defaults.set(replyReminder.storedName, forKey: Key.replyReminder) }
    }
    /// What a swipe from left to right does. One action per side: a menu of several made a long swipe stop halfway
    /// and run the wrong action.
    var leadingSwipe: SwipeChoice {
        didSet { defaults.set(leadingSwipe.rawValue, forKey: Key.leading) }
    }
    /// What a swipe from right to left does.
    var trailingSwipe: SwipeChoice {
        didSet { defaults.set(trailingSwipe.rawValue, forKey: Key.trailing) }
    }
    static let defaultLeadingSwipe = SwipeChoice.toggleRead
    static let defaultTrailingSwipe = SwipeChoice.delete

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        markRead = defaults.string(forKey: Key.markRead).flatMap(MarkRead.init(rawValue:)) ?? .immediately
        previewLines = defaults.object(forKey: Key.previewLines) == nil ? 2 : min(max(defaults.integer(forKey: Key.previewLines), 0), 3)
        expandsAllMessages = defaults.bool(forKey: Key.expandsAll)
        showsConversations = defaults.bool(forKey: Key.showsConversations)
        composeFormat = defaults.string(forKey: Key.composeFormat).flatMap(ComposeFormat.init(rawValue:)) ?? .rich
        replyReminder = defaults.string(forKey: Key.replyReminder).flatMap(ReplyReminder.init(storedName:)) ?? .off
        Key.retired.forEach(defaults.removeObject(forKey:))
        leadingSwipe = defaults.string(forKey: Key.leading).flatMap(SwipeChoice.init(rawValue:)) ?? Self.defaultLeadingSwipe
        trailingSwipe = defaults.string(forKey: Key.trailing).flatMap(SwipeChoice.init(rawValue:)) ?? Self.defaultTrailingSwipe
    }

    func resetSwipes() {
        leadingSwipe = Self.defaultLeadingSwipe
        trailingSwipe = Self.defaultTrailingSwipe
    }
}
