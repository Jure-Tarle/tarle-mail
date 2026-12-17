import Foundation

/// One suggested time of the snooze picker.
public struct SnoozeOption: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case laterToday, tomorrow, weekend, nextWeek
    }

    public let kind: Kind
    public let date: Date

    public var id: String { kind.rawValue }

    public init(kind: Kind, date: Date) {
        self.kind = kind
        self.date = date
    }

    /// Later today (18:00, only while it is at least two hours away), tomorrow 08:00, Saturday 09:00 (not on a
    /// weekend) and the following Monday 08:00 (when that is not tomorrow).
    public static func suggestions(now: Date = .now, calendar: Calendar = .current) -> [SnoozeOption] {
        var result: [SnoozeOption] = []
        if let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now), evening.timeIntervalSince(now) >= 2 * 3600 {
            result.append(SnoozeOption(kind: .laterToday, date: evening))
        }
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
        if let tomorrowStart, let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrowStart) {
            result.append(SnoozeOption(kind: .tomorrow, date: morning))
        }
        let weekday = calendar.component(.weekday, from: now)
        if weekday != 7, weekday != 1,
            let saturday = calendar.nextDate(after: now, matching: DateComponents(hour: 9, minute: 0, weekday: 7), matchingPolicy: .nextTime)
        {
            result.append(SnoozeOption(kind: .weekend, date: saturday))
        }
        // Searching from the start of tomorrow keeps a Monday before 08:00 from answering with today.
        if let tomorrowStart,
            let monday = calendar.nextDate(
                after: tomorrowStart, matching: DateComponents(hour: 8, minute: 0, weekday: 2), matchingPolicy: .nextTime),
            let tomorrowOption = result.first(where: { $0.kind == .tomorrow }), !calendar.isDate(monday, inSameDayAs: tomorrowOption.date)
        {
            result.append(SnoozeOption(kind: .nextWeek, date: monday))
        }
        return result
    }
}

/// Snoozes and unsnoozes messages through the Tarle Mail extras. Each call returns why it failed, nil when it worked.
/// The caller says what happened to the user and refreshes the cache (`session.refresh()`).
@MainActor
public enum SnoozeRunner {
    /// Hides the messages until `date`. Stops at the first message the server refuses.
    public static func snooze(_ ids: [String], until date: Date, session: AccountSession) async -> LoadFailure? {
        let api = session.services.api.mailExtras
        do {
            for id in ids { try await api.snooze(messageID: id, until: date) }
            return nil
        } catch {
            return LoadFailure(error)
        }
    }

    /// Brings the messages back to the inbox.
    public static func unsnooze(_ ids: [String], session: AccountSession) async -> LoadFailure? {
        let api = session.services.api.mailExtras
        do {
            for id in ids { try await api.clearSnooze(messageID: id) }
            return nil
        } catch {
            return LoadFailure(error)
        }
    }

    /// Takes a snooze back after the fact (the Undo of the toast): a message that cannot be restored is skipped.
    public static func undoSnooze(_ ids: [String], session: AccountSession) async {
        let api = session.services.api.mailExtras
        for id in ids { try? await api.clearSnooze(messageID: id) }
    }
}
