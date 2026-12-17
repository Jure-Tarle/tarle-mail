import Foundation

/// When to be reminded if nobody replies to a message (`mail:extras`). The server counts whole days from the send.
public enum ReplyReminder: Hashable, Sendable {
    case off
    case tomorrow
    case threeDays
    /// The coming Sunday; on a Sunday, the next one.
    case endOfWeek
    /// A day the user picked; the time of day does not matter.
    case on(Date)

    /// The server keeps a reminder for at most this many days (`MAX_FOLLOW_UP_DAYS`).
    public static let maxDays = 30

    /// What the settings offer as the start of every new message.
    public static let defaults: [ReplyReminder] = [.off, .tomorrow, .threeDays, .endOfWeek]

    /// Days to wait from `start` (the send), nil for no reminder.
    public func days(from start: Date, calendar: Calendar = .current) -> Int? {
        switch self {
        case .off:
            return nil
        case .tomorrow:
            return 1
        case .threeDays:
            return 3
        case .endOfWeek:
            let weekday = calendar.component(.weekday, from: start)
            return weekday == 1 ? 7 : 8 - weekday
        case .on(let day):
            let between = calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: day)).day ?? 1
            return min(max(between, 1), Self.maxDays)
        }
    }

    /// The last day the date picker offers.
    public static func latestDay(from start: Date, calendar: Calendar = .current) -> Date {
        calendar.startOfDay(for: calendar.date(byAdding: .day, value: maxDays, to: start) ?? start)
    }

    /// The name a default is stored under on the device.
    public var storedName: String {
        switch self {
        case .off: "off"
        case .tomorrow: "tomorrow"
        case .threeDays: "threeDays"
        case .endOfWeek: "endOfWeek"
        case .on: "custom"
        }
    }

    public init?(storedName: String) {
        guard let match = Self.defaults.first(where: { $0.storedName == storedName }) else { return nil }
        self = match
    }
}

/// The quick choices of Send Later, as Apple Mail offers them: tonight at 9 PM while that is still a while off, and
/// tomorrow at 8 AM.
public struct SendLaterChoice: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case tonight, tomorrowMorning }

    public let kind: Kind
    public let date: Date

    public static func choices(at now: Date, calendar: Calendar = .current) -> [SendLaterChoice] {
        var choices: [SendLaterChoice] = []
        if let tonight = calendar.date(bySettingHour: 21, minute: 0, second: 0, of: now), tonight.timeIntervalSince(now) >= 30 * 60 {
            choices.append(SendLaterChoice(kind: .tonight, date: tonight))
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
            let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrow) {
            choices.append(SendLaterChoice(kind: .tomorrowMorning, date: morning))
        }
        return choices
    }
}
