import Foundation
import Testing
@testable import TMFeatures

/// The reminder when nobody replies and the quick choices of Send Later, as the composer offers them.
struct SendTimingTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        calendar.locale = Locale(identifier: "de_DE")
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int = 10, _ minute: Int = 0) -> Date {
        // December 2026: the 3rd is a Thursday, the 6th a Sunday.
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    @Test func theFixedChoicesWaitTheirDays() {
        #expect(ReplyReminder.off.days(from: date(3), calendar: calendar) == nil)
        #expect(ReplyReminder.tomorrow.days(from: date(3), calendar: calendar) == 1)
        #expect(ReplyReminder.threeDays.days(from: date(3), calendar: calendar) == 3)
    }

    @Test func endOfWeekIsTheComingSunday() {
        #expect(ReplyReminder.endOfWeek.days(from: date(3), calendar: calendar) == 3, "Thursday to Sunday")
        #expect(ReplyReminder.endOfWeek.days(from: date(5), calendar: calendar) == 1, "Saturday to Sunday")
        #expect(ReplyReminder.endOfWeek.days(from: date(6), calendar: calendar) == 7, "on a Sunday, the next one")
    }

    @Test func aChosenDayCountsCalendarDaysWithinTheServerLimit() {
        #expect(ReplyReminder.on(date(10, 8)).days(from: date(3, 22), calendar: calendar) == 7)
        #expect(ReplyReminder.on(date(3, 23)).days(from: date(3, 9), calendar: calendar) == 1, "the same day waits one day")
        #expect(ReplyReminder.on(date(3, 9).addingTimeInterval(90 * 86_400)).days(from: date(3), calendar: calendar) == ReplyReminder.maxDays)
        #expect(ReplyReminder.latestDay(from: date(3), calendar: calendar) == calendar.startOfDay(for: date(3).addingTimeInterval(30 * 86_400)))
    }

    @Test func aDefaultIsStoredByName() {
        for reminder in ReplyReminder.defaults {
            #expect(ReplyReminder(storedName: reminder.storedName) == reminder)
        }
        #expect(ReplyReminder(storedName: "nonsense") == nil)
        #expect(ReplyReminder.defaults == [.off, .tomorrow, .threeDays, .endOfWeek])
    }

    @Test func sendLaterOffersTonightOnlyBeforeTheEvening() {
        #expect(SendLaterChoice.choices(at: date(3, 15), calendar: calendar).map(\.date) == [date(3, 21), date(4, 8)])
        #expect(SendLaterChoice.choices(at: date(3, 20, 31), calendar: calendar).map(\.date) == [date(4, 8)], "too close to 9 PM")
        #expect(SendLaterChoice.choices(at: date(4, 1), calendar: calendar).map(\.date) == [date(4, 21), date(5, 8)])
        #expect(SendLaterChoice.choices(at: date(3, 15), calendar: calendar).map(\.kind) == [.tonight, .tomorrowMorning])
    }
}
