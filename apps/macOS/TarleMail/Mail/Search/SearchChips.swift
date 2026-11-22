import Foundation
import TMFeatures

/// One token of a parsed search as the results header shows it (plans/01 M4.3): `from:ada` becomes a chip "From: ada".
struct SearchChip: Equatable, Identifiable {
    enum Kind: Equatable {
        case term, flag, date, invalid
    }

    var id: String
    var title: String
    var systemImage: String
    var kind: Kind
    /// A `-word` or `-is:starred`: the chip says "not".
    var isExcluded = false
}

enum SearchChips {
    static func chips(for query: SearchQuery, calendar: Calendar = .current) -> [SearchChip] {
        var chips: [SearchChip] = []
        for (index, term) in query.terms.enumerated() {
            let text = term.isPhrase ? "“\(term.text)”" : term.text
            let title: String
            let symbol: String
            switch term.field {
            case .from: title = String(localized: "From: \(text)"); symbol = "person"
            case .to: title = String(localized: "To: \(text)"); symbol = "arrowshape.turn.up.right"
            case .subject: title = String(localized: "Subject: \(text)"); symbol = "text.alignleft"
            case nil: title = text; symbol = "magnifyingglass"
            }
            chips.append(SearchChip(id: "term\(index)", title: title, systemImage: symbol, kind: .term, isExcluded: term.isExcluded))
        }
        if let value = query.hasAttachment {
            chips.append(SearchChip(
                id: "attachment", title: String(localized: "Has attachment"), systemImage: "paperclip", kind: .flag, isExcluded: !value))
        }
        if let unread = query.isUnread {
            chips.append(SearchChip(
                id: "unread", title: unread ? String(localized: "Unread") : String(localized: "Read"),
                systemImage: unread ? "circle.fill" : "circle", kind: .flag))
        }
        if let starred = query.isStarred {
            chips.append(SearchChip(
                id: "starred", title: String(localized: "Starred"), systemImage: "flag", kind: .flag, isExcluded: !starred))
        }
        if let date = query.after {
            chips.append(SearchChip(
                id: "after", title: String(localized: "After \(date.formatted(date: .abbreviated, time: .omitted))"),
                systemImage: "calendar", kind: .date))
        }
        if let date = query.before {
            chips.append(SearchChip(
                id: "before", title: String(localized: "Before \(date.formatted(date: .abbreviated, time: .omitted))"),
                systemImage: "calendar", kind: .date))
        }
        if let age = query.newer {
            chips.append(SearchChip(
                id: "newer", title: String(localized: "Newer than \(describe(age))"), systemImage: "clock", kind: .date))
        }
        if let age = query.older {
            chips.append(SearchChip(
                id: "older", title: String(localized: "Older than \(describe(age))"), systemImage: "clock", kind: .date))
        }
        for (index, issue) in query.issues.enumerated() {
            chips.append(SearchChip(
                id: "issue\(index)", title: String(localized: "Ignored: \(issue.key):\(issue.value)"),
                systemImage: "exclamationmark.triangle", kind: .invalid))
        }
        return chips
    }

    /// "7 days", "2 weeks" in the language of the user.
    private static func describe(_ age: RelativeAge) -> String {
        var components = DateComponents()
        let units: NSCalendar.Unit
        switch age.unit {
        case .hour: components.hour = age.value; units = .hour
        case .day: components.day = age.value; units = .day
        case .week: components.weekOfYear = age.value; units = .weekOfMonth
        case .month: components.month = age.value; units = .month
        case .year: components.year = age.value; units = .year
        }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = units
        return formatter.string(from: components) ?? "\(age.value)\(age.unit.rawValue)"
    }
}
