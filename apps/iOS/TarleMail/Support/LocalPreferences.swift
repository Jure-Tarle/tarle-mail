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

    /// Several actions per side (a short swipe shows them, a long one runs the first), or one action per side that a
    /// swipe runs at once.
    enum SwipeLayout: String, CaseIterable, Identifiable {
        case several, single

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .several: "Several Actions"
            case .single: "One Action per Side"
            }
        }
    }

    static let leadingSlots = 2
    static let trailingSlots = 3

    private enum Key {
        static let markRead = "tm.pref.markRead"
        static let previewLines = "tm.pref.previewLines"
        static let expandsAll = "tm.pref.expandsAll"
        static let showsConversations = "tm.pref.showsConversations"
        static let composeFormat = "tm.pref.composeFormat"
        static let replyReminder = "tm.pref.replyReminder"
        static let leading = "tm.pref.swipe.leading"
        static let trailing = "tm.pref.swipe.trailing"
        static let layout = "tm.pref.swipe.layout"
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
    var leadingSwipes: [SwipeChoice] {
        didSet { defaults.set(leadingSwipes.map(\.rawValue), forKey: Key.leading) }
    }
    var trailingSwipes: [SwipeChoice] {
        didSet { defaults.set(trailingSwipes.map(\.rawValue), forKey: Key.trailing) }
    }
    var swipeLayout: SwipeLayout {
        didSet { defaults.set(swipeLayout.rawValue, forKey: Key.layout) }
    }
    /// The swipe slots in use: with one action per side only the first slot of each side counts.
    var activeLeadingSwipes: [SwipeChoice] { swipeLayout == .single ? Array(leadingSwipes.prefix(1)) : leadingSwipes }
    var activeTrailingSwipes: [SwipeChoice] { swipeLayout == .single ? Array(trailingSwipes.prefix(1)) : trailingSwipes }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        markRead = defaults.string(forKey: Key.markRead).flatMap(MarkRead.init(rawValue:)) ?? .immediately
        previewLines = defaults.object(forKey: Key.previewLines) == nil ? 2 : min(max(defaults.integer(forKey: Key.previewLines), 0), 3)
        expandsAllMessages = defaults.bool(forKey: Key.expandsAll)
        showsConversations = defaults.bool(forKey: Key.showsConversations)
        composeFormat = defaults.string(forKey: Key.composeFormat).flatMap(ComposeFormat.init(rawValue:)) ?? .rich
        replyReminder = defaults.string(forKey: Key.replyReminder).flatMap(ReplyReminder.init(storedName:)) ?? .off
        leadingSwipes = Self.slots(defaults, Key.leading, count: Self.leadingSlots, fallback: [.archive, .snooze])
        trailingSwipes = Self.slots(defaults, Key.trailing, count: Self.trailingSlots, fallback: [.toggleRead, .toggleFlag, .delete])
        swipeLayout = defaults.string(forKey: Key.layout).flatMap(SwipeLayout.init(rawValue:)) ?? .several
    }

    func resetSwipes() {
        leadingSwipes = [.archive, .snooze]
        trailingSwipes = [.toggleRead, .toggleFlag, .delete]
        swipeLayout = .several
    }

    private static func slots(_ defaults: UserDefaults, _ key: String, count: Int, fallback: [SwipeChoice]) -> [SwipeChoice] {
        guard let stored = defaults.stringArray(forKey: key) else { return fallback }
        let choices = stored.compactMap(SwipeChoice.init(rawValue:))
        return Array((choices + Array(repeating: .none, count: count)).prefix(count))
    }
}
