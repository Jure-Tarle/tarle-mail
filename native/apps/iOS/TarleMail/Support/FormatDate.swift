import Foundation

extension Date {
    /// Time for today, a short date otherwise: what a message row shows.
    var rowTimestamp: String {
        Calendar.current.isDateInToday(self)
            ? formatted(date: .omitted, time: .shortened)
            : formatted(date: .abbreviated, time: .omitted)
    }
}
