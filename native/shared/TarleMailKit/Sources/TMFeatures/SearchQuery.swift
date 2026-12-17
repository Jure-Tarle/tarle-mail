import Foundation
import TMJMAP
import TMModel

/// Where a search looks.
public enum SearchScope: Hashable, Sendable {
    case allMailboxes
    /// A JMAP mailbox id.
    case mailbox(String)
}

/// A relative age as in `newer:7d` or `older:2w`: a count and a unit (`h`, `d`, `w`, `m`, `y`).
public struct RelativeAge: Equatable, Sendable {
    public enum Unit: Character, Sendable {
        case hour = "h", day = "d", week = "w", month = "m", year = "y"
    }

    public var value: Int
    public var unit: Unit

    public init(value: Int, unit: Unit) {
        self.value = value
        self.unit = unit
    }

    /// `7d`, `12h`, `2w`, `3m`, `1y`.
    public init?(_ text: String) {
        guard let last = text.last, let unit = Unit(rawValue: Character(last.lowercased())),
            let value = Int(text.dropLast()), value > 0
        else { return nil }
        self.init(value: value, unit: unit)
    }

    /// The moment this long before `now`.
    public func date(before now: Date, calendar: Calendar) -> Date {
        let component: Calendar.Component = switch unit {
        case .hour: .hour
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
        return calendar.date(byAdding: component, value: -value, to: now) ?? now
    }
}

/// A search typed the way the web app takes it (`src/lib/search/query-utils.ts`), in structured form: words and
/// quoted phrases, `from:` `to:` `subject:` terms, `has:attachment`, `is:unread|read|starred`, `after:` `before:`
/// (dates), `newer:` `older:` (ages) and `-` to exclude.
public struct SearchQuery: Equatable, Sendable {
    public enum Field: String, Sendable {
        case from, to, subject
    }

    public struct Term: Equatable, Sendable {
        /// Nil: the word is looked for everywhere (sender, recipients, subject, text).
        public var field: Field?
        public var text: String
        public var isPhrase: Bool
        public var isExcluded: Bool

        public init(field: Field? = nil, text: String, isPhrase: Bool = false, isExcluded: Bool = false) {
            self.field = field
            self.text = text
            self.isPhrase = isPhrase
            self.isExcluded = isExcluded
        }
    }

    /// A keyword the parser recognized but whose value it could not use. The term is dropped from the query.
    public struct Issue: Equatable, Sendable {
        public var key: String
        public var value: String
    }

    public var terms: [Term] = []
    /// `has:attachment` is true, `-has:attachment` false.
    public var hasAttachment: Bool?
    /// `is:unread` is true, `is:read` false.
    public var isUnread: Bool?
    /// `is:starred` is true, `-is:starred` false.
    public var isStarred: Bool?
    public var after: Date?
    public var before: Date?
    public var newer: RelativeAge?
    public var older: RelativeAge?
    public var issues: [Issue] = []

    public init() {}

    /// Nothing to search for.
    public var isEmpty: Bool {
        terms.isEmpty && hasAttachment == nil && isUnread == nil && isStarred == nil && after == nil && before == nil
            && newer == nil && older == nil
    }

    /// The words for the full-text index: every included term, whatever its field.
    public var indexText: String {
        terms.filter { !$0.isExcluded }.map(\.text).joined(separator: " ")
    }

    /// Messages must be received at or after this moment (`after:` and `newer:`, the later one wins).
    public func earliest(now: Date, calendar: Calendar) -> Date? {
        [after, newer?.date(before: now, calendar: calendar)].compactMap { $0 }.max()
    }

    /// Messages must be received before this moment (`before:` and `older:`, the earlier one wins).
    public func latest(now: Date, calendar: Calendar) -> Date? {
        [before, older?.date(before: now, calendar: calendar)].compactMap { $0 }.min()
    }

    // MARK: Parsing

    public static func parse(_ text: String, calendar: Calendar = .current) -> SearchQuery {
        var query = SearchQuery()
        for token in tokens(in: text) {
            query.add(token, calendar: calendar)
        }
        return query
    }

    private struct Token {
        var isNegated: Bool
        var raw: String
        /// The token began with a quote: a phrase.
        var isQuoted: Bool
    }

    /// Splits at whitespace outside quotes. A leading `-` marks an exclusion; an unclosed quote runs to the end.
    private static func tokens(in text: String) -> [Token] {
        var result: [Token] = []
        var current = ""
        var inQuotes = false
        var started = false
        var negated = false
        var quotedStart = false
        func flush() {
            if started, !current.isEmpty || quotedStart { result.append(Token(isNegated: negated, raw: current, isQuoted: quotedStart)) }
            current = ""
            started = false
            negated = false
            quotedStart = false
        }
        var characters = Array(text)[...]
        while let character = characters.popFirst() {
            if character == "\"" {
                if current.isEmpty, !inQuotes { quotedStart = true }
                started = true
                inQuotes.toggle()
                current.append(character)
            } else if character.isWhitespace && !inQuotes {
                flush()
            } else if character == "-", !started, let next = characters.first, !next.isWhitespace {
                started = true
                negated = true
            } else {
                started = true
                current.append(character)
            }
        }
        flush()
        return result
    }

    private static func unquoted(_ text: String) -> String {
        text.replacingOccurrences(of: "\"", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private mutating func add(_ token: Token, calendar: Calendar) {
        let raw = token.raw
        let keyEnd = raw.firstIndex(of: ":")
        let quoteStart = raw.firstIndex(of: "\"")
        if !token.isQuoted, let keyEnd, quoteStart.map({ keyEnd < $0 }) ?? true, keyEnd != raw.startIndex {
            let key = raw[..<keyEnd].lowercased()
            let rawValue = String(raw[raw.index(after: keyEnd)...])
            let value = Self.unquoted(rawValue)
            if addKeyword(key, value: value, rawValue: rawValue, negated: token.isNegated, calendar: calendar) { return }
        }
        let value = Self.unquoted(raw)
        guard !value.isEmpty else { return }
        terms.append(Term(text: value, isPhrase: token.isQuoted, isExcluded: token.isNegated))
    }

    /// False when `key` is not a keyword: the token is then a plain word that happens to contain a colon.
    private mutating func addKeyword(_ key: String, value: String, rawValue: String, negated: Bool, calendar: Calendar) -> Bool {
        func reject() { issues.append(Issue(key: key, value: value)) }
        switch key {
        case "from", "to", "subject":
            if !value.isEmpty, let field = Field(rawValue: key) {
                terms.append(Term(field: field, text: value, isPhrase: rawValue.contains("\""), isExcluded: negated))
            } else {
                reject()
            }
        case "has":
            if value.lowercased() == "attachment" { hasAttachment = !negated } else { reject() }
        case "is":
            switch value.lowercased() {
            case "unread": isUnread = !negated
            case "read": isUnread = negated
            case "starred", "flagged": isStarred = !negated
            default: reject()
            }
        case "after", "before":
            if let date = Self.date(from: value, calendar: calendar), !negated {
                if key == "after" { after = date } else { before = date }
            } else {
                reject()
            }
        case "newer", "older":
            if let age = RelativeAge(value), !negated {
                if key == "newer" { newer = age } else { older = age }
            } else {
                reject()
            }
        default:
            return false
        }
        return true
    }

    /// `2024-03-01` or `2024/03/01`, as the start of that day.
    static func date(from text: String, calendar: Calendar) -> Date? {
        let parts = text.split(whereSeparator: { $0 == "-" || $0 == "/" }).map { Int($0) }
        guard parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2], year > 1900 else { return nil }
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        guard back.year == year, back.month == month, back.day == day else { return nil }
        return date
    }

    // MARK: Server filter

    /// The query as a JMAP `Email/query` filter, or nil when there is nothing to restrict.
    public func jmapFilter(scope: SearchScope, now: Date = Date(), calendar: Calendar = .current) -> EmailFilter? {
        var filters: [EmailFilter] = []
        for term in terms {
            var condition = EmailFilterCondition()
            switch term.field {
            case .from: condition.from = term.text
            case .to: condition.to = term.text
            case .subject: condition.subject = term.text
            case nil: condition.text = term.text
            }
            filters.append(term.isExcluded ? .not(.condition(condition)) : .condition(condition))
        }
        if let hasAttachment { filters.append(.condition(EmailFilterCondition(hasAttachment: hasAttachment))) }
        if let isUnread {
            filters.append(.condition(isUnread ? EmailFilterCondition(notKeyword: .seen) : EmailFilterCondition(hasKeyword: .seen)))
        }
        if let isStarred {
            filters.append(.condition(isStarred ? EmailFilterCondition(hasKeyword: .flagged) : EmailFilterCondition(notKeyword: .flagged)))
        }
        if let earliest = earliest(now: now, calendar: calendar) { filters.append(.condition(EmailFilterCondition(after: earliest))) }
        if let latest = latest(now: now, calendar: calendar) { filters.append(.condition(EmailFilterCondition(before: latest))) }
        if case .mailbox(let id) = scope, let ref = MailboxRef(encoded: id) {
            filters.append(.condition(EmailFilterCondition(inMailbox: ref)))
        }
        switch filters.count {
        case 0: return nil
        case 1: return filters[0]
        default: return .and(filters)
        }
    }

    // MARK: Local matching

    /// Whether a cached email satisfies the query. Words and phrases without a field are not checked here: the
    /// full-text index already found them, in the body too, which this check cannot see.
    public func matches(_ email: EmailSummary, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        if let hasAttachment, email.hasAttachment != hasAttachment { return false }
        if let isUnread, email.isUnread != isUnread { return false }
        if let isStarred, email.isFlagged != isStarred { return false }
        if let earliest = earliest(now: now, calendar: calendar), email.receivedAt < earliest { return false }
        if let latest = latest(now: now, calendar: calendar), email.receivedAt >= latest { return false }
        for term in terms {
            let haystack: String
            switch term.field {
            case .from: haystack = Self.fold(email.from.map(\.formatted).joined(separator: " "))
            case .to: haystack = Self.fold(email.to.map(\.formatted).joined(separator: " "))
            case .subject: haystack = Self.fold(email.subject ?? "")
            case nil:
                guard term.isExcluded else { continue }
                haystack = Self.fold(
                    ([email.subject ?? "", email.preview] + email.from.map(\.formatted) + email.to.map(\.formatted)).joined(separator: " "))
            }
            if haystack.contains(Self.fold(term.text)) == term.isExcluded { return false }
        }
        return true
    }

    private static func fold(_ text: String) -> String {
        text.replacingOccurrences(of: "ß", with: "ss").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
