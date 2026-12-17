import Foundation
import Testing
@testable import TMFeatures

struct SnoozeOptionTests {
    private let berlin: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()

    /// A local time in Berlin.
    private func local(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, year: Int = 2026) -> Date {
        berlin.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func suggestions(_ now: Date) -> [SnoozeOption.Kind: Date] {
        Dictionary(SnoozeOption.suggestions(now: now, calendar: berlin).map { ($0.kind, $0.date) }) { first, _ in first }
    }

    private func kinds(_ now: Date) -> [SnoozeOption.Kind] {
        SnoozeOption.suggestions(now: now, calendar: berlin).map(\.kind)
    }

    // 2026-11-25 is a Wednesday.

    @Test func aWeekdayMorningOffersAllFourTimes() {
        let result = suggestions(local(11, 25, 10))
        #expect(kinds(local(11, 25, 10)) == [.laterToday, .tomorrow, .weekend, .nextWeek])
        #expect(result[.laterToday] == local(11, 25, 18))
        #expect(result[.tomorrow] == local(11, 26, 8))
        #expect(result[.weekend] == local(11, 28, 9))
        #expect(result[.nextWeek] == local(11, 30, 8))
    }

    @Test func laterTodayNeedsTwoHoursBeforeSixInTheEvening() {
        #expect(kinds(local(11, 25, 16)).contains(.laterToday))
        #expect(!kinds(local(11, 25, 16, 1)).contains(.laterToday))
        #expect(!kinds(local(11, 25, 20)).contains(.laterToday))
        #expect(kinds(local(11, 25, 20)) == [.tomorrow, .weekend, .nextWeek])
    }

    @Test func onFridayTomorrowAndTheWeekendAreBothSaturday() {
        let result = suggestions(local(11, 27, 9))
        #expect(result[.tomorrow] == local(11, 28, 8))
        #expect(result[.weekend] == local(11, 28, 9))
        #expect(result[.nextWeek] == local(11, 30, 8))
    }

    @Test func onSaturdayThereIsNoWeekendOption() {
        let result = suggestions(local(11, 28, 10))
        #expect(kinds(local(11, 28, 10)) == [.laterToday, .tomorrow, .nextWeek])
        #expect(result[.tomorrow] == local(11, 29, 8))
        #expect(result[.nextWeek] == local(11, 30, 8))
    }

    @Test func onSundayTomorrowIsMondayAndNextWeekIsLeftOut() {
        let result = suggestions(local(11, 29, 10))
        #expect(kinds(local(11, 29, 10)) == [.laterToday, .tomorrow])
        #expect(result[.tomorrow] == local(11, 30, 8))
    }

    @Test func onMondayBeforeEightNextWeekIsTheFollowingMonday() {
        // 2026-11-30 is a Monday.
        for hour in [0, 7] {
            let now = local(11, 30, hour)
            let result = suggestions(now)
            #expect(result[.tomorrow] == local(12, 1, 8))
            #expect(result[.nextWeek] == local(12, 7, 8))
            #expect(kinds(now).contains(.nextWeek))
        }
        #expect(suggestions(local(11, 30, 9))[.nextWeek] == local(12, 7, 8))
    }

    @Test func nextWeekAcrossTheFallBackIsStillMondayEight() {
        // Monday 2026-10-19 early: the following Monday 2026-10-26 is after the change on Sunday 10-25.
        let result = suggestions(local(10, 19, 6))
        #expect(result[.nextWeek] == Date(timeIntervalSince1970: ISO.utc(2026, 10, 26, 7)))
        // Monday 2026-03-23 early: the following Monday 2026-03-30 is after the spring change on 03-29.
        let spring = suggestions(local(3, 23, 6))
        #expect(spring[.nextWeek] == Date(timeIntervalSince1970: ISO.utc(2026, 3, 30, 6)))
    }

    @Test func idsAreStablePerKind() {
        let ids = SnoozeOption.suggestions(now: local(11, 25, 10), calendar: berlin).map(\.id)
        #expect(ids == ["laterToday", "tomorrow", "weekend", "nextWeek"])
    }

    // MARK: Daylight saving

    @Test func springForwardKeepsTheWallClockTimes() {
        // Europe/Berlin moves from 02:00 to 03:00 on Sunday 2026-03-29.
        let now = local(3, 28, 20)
        let result = suggestions(now)
        #expect(result[.tomorrow] == local(3, 29, 8))
        // 08:00 CEST is 06:00 UTC, one hour earlier than on a normal day.
        #expect(result[.tomorrow] == Date(timeIntervalSince1970: ISO.utc(2026, 3, 29, 6)))
        #expect(result[.nextWeek] == local(3, 30, 8))
        #expect(result[.nextWeek] == Date(timeIntervalSince1970: ISO.utc(2026, 3, 30, 6)))
    }

    @Test func laterTodayOnTheSpringForwardDayIsStillSixInTheEvening() {
        let result = suggestions(local(3, 29, 10))
        #expect(result[.laterToday] == Date(timeIntervalSince1970: ISO.utc(2026, 3, 29, 16)))
    }

    @Test func fallBackKeepsTheWallClockTimes() {
        // Europe/Berlin moves from 03:00 back to 02:00 on Sunday 2026-10-25.
        let now = local(10, 24, 20)
        let result = suggestions(now)
        #expect(result[.tomorrow] == local(10, 25, 8))
        // 08:00 CET is 07:00 UTC.
        #expect(result[.tomorrow] == Date(timeIntervalSince1970: ISO.utc(2026, 10, 25, 7)))
        #expect(result[.nextWeek] == Date(timeIntervalSince1970: ISO.utc(2026, 10, 26, 7)))
    }
}

/// Seconds since 1970 of a UTC time, for assertions that must not depend on a calendar.
private enum ISO {
    static func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> TimeInterval {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!.timeIntervalSince1970
    }
}
