import Foundation
import SwiftUI

/// Converts between the editor's `AttributedString` and the HTML the message carries. It covers what the keyboard
/// bar can set (bold, italic, underline, strikethrough, links, a marker and a text colour from a fixed palette, lists)
/// plus paragraphs and quoted lines; other markup of a reply, forward or signature is reduced to its text. A quoted
/// line starts with `> ` in the editor and becomes a `<blockquote>`; a list line starts with `• ` or `1. ` and becomes
/// an `<li>`, so both survive the round trip.
enum RichText {
    struct Style: Equatable {
        var bold = false
        var italic = false
        var underline = false
        var strike = false
        var link: URL?
        var marker: Marker?
        var ink: Ink?
    }

    /// The highlighter colours. Fixed values, so a colour read back from HTML is the same as the one set.
    enum Marker: String, CaseIterable, Identifiable {
        case yellow = "FFE66D", green = "B8F2B0", blue = "BFE0FF", pink = "FFC7E3"

        var id: String { rawValue }
        var color: Color { Color(hex: rawValue) }
        var title: LocalizedStringKey {
            switch self {
            case .yellow: "Yellow"
            case .green: "Green"
            case .blue: "Blue"
            case .pink: "Pink"
            }
        }
    }

    /// The text colours, readable on the light page a mail is shown on.
    enum Ink: String, CaseIterable, Identifiable {
        case red = "D70015", orange = "C93400", green = "248A3D", blue = "0040DD", purple = "8944AB", gray = "6E6E73"

        var id: String { rawValue }
        var color: Color { Color(hex: rawValue) }
        var title: LocalizedStringKey {
            switch self {
            case .red: "Red"
            case .orange: "Orange"
            case .green: "Green"
            case .blue: "Blue"
            case .purple: "Purple"
            case .gray: "Gray"
            }
        }
    }

    enum ListKind { case bulleted, numbered }

    static let bullet = "• "

    /// The list prefix a line starts with (`• ` or `12. `), nil for an ordinary line.
    static func listPrefix(of line: Substring) -> (kind: ListKind, length: Int)? {
        if line.hasPrefix(bullet) { return (.bulleted, bullet.count) }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3, line.dropFirst(digits.count).hasPrefix(". ") else { return nil }
        return (.numbered, digits.count + 2)
    }

    /// Turns the lines `lines` (0-based) into a list of `kind`, or back into plain lines when they all are one already.
    static func togglingList(_ kind: ListKind, in text: AttributedString, lines: ClosedRange<Int>) -> AttributedString {
        let string = String(text.characters)
        let all = string.split(separator: "\n", omittingEmptySubsequences: false)
        let chosen = lines.clamped(to: 0...max(all.count - 1, 0))
        let removing = chosen.allSatisfy { listPrefix(of: all[$0])?.kind == kind }
        var result = AttributedString()
        var offset = 0
        for (index, line) in all.enumerated() {
            let start = text.characters.index(text.startIndex, offsetBy: offset)
            let end = text.characters.index(start, offsetBy: line.count)
            var piece = AttributedString(text[start..<end])
            if chosen.contains(index) {
                if let prefix = listPrefix(of: line) {
                    piece.removeSubrange(piece.startIndex..<piece.characters.index(piece.startIndex, offsetBy: prefix.length))
                }
                if !removing {
                    let marker = kind == .bulleted ? bullet : "\(index - chosen.lowerBound + 1). "
                    piece.insert(AttributedString(marker), at: piece.startIndex)
                }
            }
            result.append(piece)
            if index < all.count - 1 { result.append(AttributedString("\n")) }
            offset += line.count + 1
        }
        return result
    }

    static func togglingList(_ kind: ListKind, in text: String, lines: ClosedRange<Int>) -> String {
        String(togglingList(kind, in: AttributedString(text), lines: lines).characters)
    }

    // MARK: HTML to the editor

    static func attributed(fromHTML html: String) -> AttributedString {
        var parser = Parser()
        return parser.parse(html)
    }

    private struct Parser {
        var output = AttributedString()
        var style = Style()
        var styleStack: [Style] = []
        var quoteDepth = 0
        /// Open lists, innermost last: ordered or not, and the number of the last item.
        var lists: [(ordered: Bool, count: Int)] = []
        var pendingItem: String?
        var skipping = 0
        var atLineStart = true
        var lastWasSpace = true

        mutating func parse(_ html: String) -> AttributedString {
            var index = html.startIndex
            while index < html.endIndex {
                if html[index] == "<", let close = html[index...].firstIndex(of: ">") {
                    tag(String(html[html.index(after: index)..<close]))
                    index = html.index(after: close)
                } else {
                    let next = html[index...].firstIndex(of: "<") ?? html.endIndex
                    text(String(html[index..<next]))
                    index = next
                }
            }
            while output.characters.last == "\n" { output.characters.removeLast() }
            return output
        }

        private mutating func tag(_ raw: String) {
            var body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if body.hasPrefix("!") || body.hasPrefix("?") { return }
            let closing = body.hasPrefix("/")
            if closing { body.removeFirst() }
            if body.hasSuffix("/") { body.removeLast() }
            let name = body.prefix { !$0.isWhitespace }.lowercased()
            switch name {
            case "style", "script", "head", "title":
                skipping += closing ? -1 : 1
                skipping = max(skipping, 0)
            case "b", "strong": toggle(closing) { $0.bold = true }
            case "i", "em": toggle(closing) { $0.italic = true }
            case "u": toggle(closing) { $0.underline = true }
            case "s", "strike", "del": toggle(closing) { $0.strike = true }
            case "a":
                toggle(closing) { $0.link = Self.href(in: body) }
            case "mark":
                toggle(closing) { $0.marker = .yellow }
            case "span", "font":
                toggle(closing) { style in
                    if let marker = Self.color(named: "background-color", in: body).flatMap(Marker.init(rawValue:)) { style.marker = marker }
                    if let ink = Self.color(named: "color", in: body).flatMap(Ink.init(rawValue:)) { style.ink = ink }
                }
            case "ul", "ol":
                newline()
                if closing { _ = lists.popLast() } else { lists.append((name == "ol", 0)) }
            case "li":
                newline()
                if !closing, !lists.isEmpty {
                    lists[lists.count - 1].count += 1
                    let list = lists[lists.count - 1]
                    pendingItem = list.ordered ? "\(list.count). " : RichText.bullet
                }
            case "br":
                newline(force: true)
            case "blockquote":
                newline()
                quoteDepth = max(0, quoteDepth + (closing ? -1 : 1))
            case "p", "div", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "table", "pre", "hr":
                newline()
            default:
                break
            }
        }

        private mutating func toggle(_ closing: Bool, _ change: (inout Style) -> Void) {
            if closing {
                style = styleStack.popLast() ?? Style()
            } else {
                styleStack.append(style)
                change(&style)
            }
        }

        /// The hex value of a CSS colour property in the tag's style, upper-cased without `#`; nil when it is missing or
        /// not a six-digit hex colour.
        private static func color(named property: String, in tag: String) -> String? {
            let pattern = #"(^|[;\s"'])"# + property + #"\s*:\s*#([0-9a-fA-F]{6})"#
            guard let range = tag.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
            return String(tag[range].suffix(6)).uppercased()
        }

        private static func href(in tag: String) -> URL? {
            guard let range = tag.range(of: #"href\s*=\s*("([^"]*)"|'([^']*)')"#, options: [.regularExpression, .caseInsensitive]) else {
                return nil
            }
            let attribute = tag[range]
            let value = attribute.drop { $0 != "\"" && $0 != "'" }.dropFirst().dropLast()
            return URL(string: Entities.decode(String(value)))
        }

        private mutating func newline(force: Bool = false) {
            guard skipping == 0 else { return }
            if force || (!output.characters.isEmpty && output.characters.last != "\n") { output.append(AttributedString("\n")) }
            atLineStart = true
            lastWasSpace = true
        }

        private mutating func text(_ raw: String) {
            guard skipping == 0 else { return }
            var collapsed = ""
            for character in Entities.decode(raw) {
                if character.isWhitespace && character != "\u{00A0}" {
                    if !lastWasSpace { collapsed.append(" ") }
                    lastWasSpace = true
                } else {
                    collapsed.append(character)
                    lastWasSpace = false
                }
            }
            guard !collapsed.isEmpty else { return }
            if atLineStart {
                if quoteDepth > 0 { append(String(repeating: "> ", count: quoteDepth), style: Style()) }
                if let item = pendingItem { append(item, style: Style()) }
                pendingItem = nil
                atLineStart = false
            }
            append(collapsed, style: style)
        }

        private mutating func append(_ text: String, style: Style) {
            var piece = AttributedString(text)
            if style.bold || style.italic {
                var font = Font.body
                if style.bold { font = font.bold() }
                if style.italic { font = font.italic() }
                piece.font = font
            }
            if style.underline { piece.underlineStyle = .single }
            if style.strike { piece.strikethroughStyle = .single }
            if let link = style.link { piece.link = link }
            if let marker = style.marker { piece.backgroundColor = marker.color }
            if let ink = style.ink { piece.foregroundColor = ink.color }
            output.append(piece)
        }
    }

    // MARK: The editor to HTML

    static func plainText(from text: AttributedString) -> String {
        String(text.characters)
    }

    static func html(from text: AttributedString, context: Font.Context) -> String {
        var lines: [[(Character, Style)]] = [[]]
        for run in text.runs {
            let resolved = (run.font ?? .default).resolve(in: context)
            let intent = run.inlinePresentationIntent ?? []
            let style = Style(
                bold: resolved.isBold || intent.contains(.stronglyEmphasized),
                italic: resolved.isItalic || intent.contains(.emphasized), underline: run.underlineStyle != nil,
                strike: run.strikethroughStyle != nil, link: run.link,
                marker: Marker.allCases.first { $0.color == run.backgroundColor },
                ink: Ink.allCases.first { $0.color == run.foregroundColor })
            for character in text[run.range].characters {
                if character == "\n" { lines.append([]) } else { lines[lines.count - 1].append((character, style)) }
            }
        }
        var html = ""
        var openQuotes = 0
        var openList: ListKind?
        for var line in lines {
            var depth = 0
            while line.first?.0 == ">" {
                line.removeFirst()
                if line.first?.0 == " " { line.removeFirst() }
                depth += 1
            }
            while openQuotes < depth {
                html += "<blockquote>"
                openQuotes += 1
            }
            while openQuotes > depth {
                html += "</blockquote>"
                openQuotes -= 1
            }
            let item = depth == 0 ? listPrefix(of: Substring(String(line.map(\.0)))) : nil
            if openList != item?.kind {
                if let open = openList { html += open == .bulleted ? "</ul>" : "</ol>" }
                if let kind = item?.kind { html += kind == .bulleted ? "<ul>" : "<ol>" }
                openList = item?.kind
            }
            if let item {
                html += "<li>\(inlineHTML(Array(line.dropFirst(item.length))))</li>"
                continue
            }
            let inline = inlineHTML(line)
            if depth > 0 {
                html += inline.isEmpty ? "<br>" : inline + "<br>"
            } else {
                html += inline.isEmpty ? "<div><br></div>" : "<div>\(inline)</div>"
            }
        }
        if let open = openList { html += open == .bulleted ? "</ul>" : "</ol>" }
        html += String(repeating: "</blockquote>", count: openQuotes)
        return html
    }

    private static func inlineHTML(_ line: [(Character, Style)]) -> String {
        var html = ""
        var index = 0
        while index < line.count {
            let style = line[index].1
            var end = index
            var text = ""
            while end < line.count, line[end].1 == style {
                text.append(line[end].0)
                end += 1
            }
            html += wrap(escape(text), style)
            index = end
        }
        return html
    }

    private static func wrap(_ text: String, _ style: Style) -> String {
        var result = text
        if style.bold { result = "<b>\(result)</b>" }
        if style.italic { result = "<i>\(result)</i>" }
        if style.underline { result = "<u>\(result)</u>" }
        if style.strike { result = "<s>\(result)</s>" }
        if let ink = style.ink { result = "<span style=\"color:#\(ink.rawValue)\">\(result)</span>" }
        if let marker = style.marker { result = "<span style=\"background-color:#\(marker.rawValue)\">\(result)</span>" }
        if let link = style.link { result = "<a href=\"\(escape(link.absoluteString))\">\(result)</a>" }
        return result
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

private enum Entities {
    private static let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}"]

    static func decode(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "&", let semicolon = text[index...].prefix(10).firstIndex(of: ";") {
                let name = String(text[text.index(after: index)..<semicolon])
                if let value = decode(entity: name) {
                    result += value
                    index = text.index(after: semicolon)
                    continue
                }
            }
            result.append(text[index])
            index = text.index(after: index)
        }
        return result
    }

    private static func decode(entity name: String) -> String? {
        if let value = named[name.lowercased()] { return value }
        guard name.hasPrefix("#") else { return nil }
        let digits = name.dropFirst()
        let code = digits.lowercased().hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        return code.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
    }
}

private extension Color {
    /// A colour from six hex digits (`RRGGBB`), as the palettes of ``RichText`` store them.
    init(hex: String) {
        let value = UInt32(hex, radix: 16) ?? 0
        self.init(
            .sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255)
    }
}
