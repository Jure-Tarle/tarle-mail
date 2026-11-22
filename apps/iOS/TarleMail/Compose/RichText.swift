import Foundation
import SwiftUI

/// Converts between the editor's `AttributedString` and the HTML the message carries. It covers what the keyboard
/// toolbar can set (bold, italic, underline, strikethrough, links) plus paragraphs and quoted lines; other markup of
/// a reply, forward or signature is reduced to its text. A quoted line starts with `> ` in the editor and becomes a
/// `<blockquote>` in the HTML, so quotes survive the round trip.
enum RichText {
    struct Style: Equatable {
        var bold = false
        var italic = false
        var underline = false
        var strike = false
        var link: URL?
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
            case "br":
                newline(force: true)
            case "blockquote":
                newline()
                quoteDepth = max(0, quoteDepth + (closing ? -1 : 1))
            case "p", "div", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "table", "ul", "ol", "pre", "hr":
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
                strike: run.strikethroughStyle != nil, link: run.link)
            for character in text[run.range].characters {
                if character == "\n" { lines.append([]) } else { lines[lines.count - 1].append((character, style)) }
            }
        }
        var html = ""
        var openQuotes = 0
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
            let inline = inlineHTML(line)
            if depth > 0 {
                html += inline.isEmpty ? "<br>" : inline + "<br>"
            } else {
                html += inline.isEmpty ? "<div><br></div>" : "<div>\(inline)</div>"
            }
        }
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
