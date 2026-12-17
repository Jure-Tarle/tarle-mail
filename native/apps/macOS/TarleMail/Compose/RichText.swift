import Foundation
import SwiftUI

/// The bridge between the composer's HTML (what `ComposeBuilder` and the stored draft carry) and the `AttributedString`
/// of the `TextEditor` (plans/01 M5.1).
///
/// The editor keeps lists and quotes as text the way plain-text mail does (`• item`, `1. item`, `> quoted`), so the same
/// text is the plain-text body and the structure survives editing. Bold, italic, underline, strike and links are
/// attributes. Anything else in the HTML (images, tables, styles) is reduced to its text.
enum RichText {
    // MARK: HTML to text

    static func attributed(fromHTML html: String) -> AttributedString {
        var reader = HTMLReader()
        reader.read(html)
        return reader.finish()
    }

    // MARK: Text to HTML

    /// Block structure: one `<div>` per line, `<ul>`/`<ol>` for list lines, `<blockquote type="cite">` per quote level.
    static func html(from text: AttributedString, context: Font.Context) -> String {
        var output = ""
        var depth = 0
        var list: Line.Kind?
        func closeList() {
            if let open = list { output += open == .ordered ? "</ol>" : "</ul>" }
            list = nil
        }
        for line in lines(of: text) {
            let parsed = Line(line)
            while depth > parsed.quoteDepth {
                closeList()
                output += "</blockquote>"
                depth -= 1
            }
            if depth < parsed.quoteDepth { closeList() }
            while depth < parsed.quoteDepth {
                output += "<blockquote type=\"cite\">"
                depth += 1
            }
            let inline = inlineHTML(parsed.content, context: context)
            switch parsed.kind {
            case .ordered, .bullet:
                if list != parsed.kind {
                    closeList()
                    output += parsed.kind == .ordered ? "<ol>" : "<ul>"
                    list = parsed.kind
                }
                output += "<li>\(inline)</li>"
            case .paragraph:
                closeList()
                output += "<div>\(inline.isEmpty ? "<br>" : inline)</div>"
            }
        }
        closeList()
        while depth > 0 {
            output += "</blockquote>"
            depth -= 1
        }
        return output
    }

    static func plain(from text: AttributedString) -> String {
        String(text.characters)
    }

    // MARK: Lines

    static func lines(of text: AttributedString) -> [AttributedSubstring] {
        var result: [AttributedSubstring] = []
        var start = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.characters.index(after: index)
            if text.characters[index] == "\n" {
                result.append(text[start..<index])
                start = next
            }
            index = next
        }
        result.append(text[start..<text.endIndex])
        return result
    }

    /// One line of the editor split into its marker and its content.
    struct Line {
        enum Kind { case paragraph, bullet, ordered }

        var quoteDepth = 0
        var kind = Kind.paragraph
        var content: AttributedSubstring

        init(_ line: AttributedSubstring) {
            let characters = line.characters
            var index = characters.startIndex
            // `>` levels, each with an optional space.
            while index < characters.endIndex, characters[index] == ">" {
                quoteDepth += 1
                index = characters.index(after: index)
                if index < characters.endIndex, characters[index] == " " { index = characters.index(after: index) }
            }
            var marker = index
            while marker < characters.endIndex, characters[marker] == " " { marker = characters.index(after: marker) }
            if marker < characters.endIndex, characters[marker] == "•" {
                let after = characters.index(after: marker)
                if after < characters.endIndex, characters[after] == " " {
                    kind = .bullet
                    index = characters.index(after: after)
                }
            } else {
                var digits = marker
                while digits < characters.endIndex, characters[digits].isASCII, characters[digits].isNumber {
                    digits = characters.index(after: digits)
                }
                if digits > marker, digits < characters.endIndex, characters[digits] == "." {
                    let after = characters.index(after: digits)
                    if after < characters.endIndex, characters[after] == " " {
                        kind = .ordered
                        index = characters.index(after: after)
                    }
                }
            }
            content = line[index..<line.endIndex]
        }
    }

    private static func inlineHTML(_ content: AttributedSubstring, context: Font.Context) -> String {
        var result = ""
        for run in content.runs {
            var piece = escape(String(content[run.range].characters))
            guard !piece.isEmpty else { continue }
            if let font = run.font {
                let resolved = font.resolve(in: context)
                if resolved.isBold { piece = "<b>\(piece)</b>" }
                if resolved.isItalic { piece = "<i>\(piece)</i>" }
            }
            if run.underlineStyle != nil { piece = "<u>\(piece)</u>" }
            if run.strikethroughStyle != nil { piece = "<s>\(piece)</s>" }
            if let link = run.link, ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? "") {
                piece = "<a href=\"\(escape(link.absoluteString))\">\(piece)</a>"
            }
            result += piece
        }
        return result
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

// MARK: - HTML reader

/// A small reader for the HTML the composer produces and `ComposeBuilder` quotes: it follows inline styles, block
/// breaks, lists, block quotes and links, and ignores scripts, styles and everything it does not know.
private struct HTMLReader {
    private var output = AttributedString()
    private var bold = 0, italic = 0, underline = 0, strike = 0
    private var links: [URL?] = []
    private var lists: [(ordered: Bool, count: Int)] = []
    private var quoteDepth = 0
    private var skipping = 0
    private var atLineStart = true
    private var blankPending = false
    /// Right after `<blockquote>`: the first paragraph of the quote needs no blank line before it.
    private var openedQuote = false
    private var marker: String?

    mutating func read(_ html: String) {
        var text = ""
        var index = html.startIndex
        while index < html.endIndex {
            if html[index] == "<", let close = html[index...].firstIndex(of: ">") {
                flush(&text)
                tag(String(html[html.index(after: index)..<close]))
                index = html.index(after: close)
            } else {
                text.append(html[index])
                index = html.index(after: index)
            }
        }
        flush(&text)
    }

    mutating func finish() -> AttributedString {
        while output.characters.last == "\n" { output.characters.removeLast() }
        return output
    }

    // MARK: Tags

    private mutating func tag(_ raw: String) {
        if raw.hasPrefix("!") || raw.hasPrefix("?") { return }
        let closing = raw.hasPrefix("/")
        let body = closing ? String(raw.dropFirst()) : raw
        let name = body.prefix { !$0.isWhitespace && $0 != "/" }.lowercased()
        if skipping > 0 {
            if ["script", "style", "head", "title"].contains(name) { skipping += closing ? -1 : 1 }
            return
        }
        switch name {
        case "script", "style", "head", "title":
            if !closing { skipping += 1 }
        case "b", "strong": bold = max(0, bold + (closing ? -1 : 1))
        case "i", "em", "cite": italic = max(0, italic + (closing ? -1 : 1))
        case "u", "ins": underline = max(0, underline + (closing ? -1 : 1))
        case "s", "strike", "del": strike = max(0, strike + (closing ? -1 : 1))
        case "a":
            if closing { _ = links.popLast() } else { links.append(Self.href(in: body)) }
        case "br":
            lineBreak()
        case "p", "h1", "h2", "h3", "h4", "h5", "h6", "table", "pre":
            endLine()
            if !openedQuote { blankPending = true }
        case "div", "tr", "section", "article", "header", "footer":
            endLine()
        case "blockquote":
            endLine()
            quoteDepth = max(0, quoteDepth + (closing ? -1 : 1))
            blankPending = closing
            openedQuote = !closing
        case "ul", "ol":
            endLine()
            if closing {
                _ = lists.popLast()
                blankPending = lists.isEmpty
            } else {
                lists.append((name == "ol", 0))
            }
        case "li":
            endLine()
            if !closing, !lists.isEmpty {
                lists[lists.count - 1].count += 1
                let entry = lists[lists.count - 1]
                marker = String(repeating: "  ", count: lists.count - 1) + (entry.ordered ? "\(entry.count). " : "• ")
            }
        default:
            break
        }
    }

    private static func href(in tag: String) -> URL? {
        guard let range = tag.range(of: #"href\s*=\s*("([^"]*)"|'([^']*)')"#, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        let attribute = tag[range].drop { $0 != "\"" && $0 != "'" }.dropFirst().dropLast()
        return URL(string: decode(String(attribute)))
    }

    // MARK: Text

    private mutating func flush(_ text: inout String) {
        defer { text = "" }
        guard skipping == 0, !text.isEmpty else { return }
        var decoded = Self.decode(text)
        decoded = decoded.replacingOccurrences(of: #"[ \t\r\n]+"#, with: " ", options: .regularExpression)
        if atLineStart { decoded = String(decoded.drop { $0 == " " }) }
        guard !decoded.isEmpty else { return }
        startLine()
        var piece = AttributedString(decoded)
        if bold > 0 || italic > 0 {
            var font = Font.body
            if bold > 0 { font = font.bold() }
            if italic > 0 { font = font.italic() }
            piece.font = font
        }
        if underline > 0 { piece.underlineStyle = .single }
        if strike > 0 { piece.strikethroughStyle = .single }
        if let link = links.last(where: { $0 != nil }) ?? nil { piece.link = link }
        output.append(piece)
    }

    /// The quote prefix, the list marker and a pending blank line, before the first text of a line.
    private mutating func startLine() {
        guard atLineStart else { return }
        if blankPending, !output.characters.isEmpty {
            output.append(AttributedString(String(repeating: ">", count: quoteDepth) + "\n"))
        }
        blankPending = false
        openedQuote = false
        atLineStart = false
        if quoteDepth > 0 { output.append(AttributedString(String(repeating: ">", count: quoteDepth) + " ")) }
        if let marker {
            output.append(AttributedString(marker))
            self.marker = nil
        }
    }

    /// `<br>`: an empty line at the start of a line, else the end of the line.
    private mutating func lineBreak() {
        if atLineStart {
            startLine()
            if quoteDepth > 0 { output.characters.removeLast() }
        }
        output.append(AttributedString("\n"))
        atLineStart = true
    }

    private mutating func endLine() {
        if !atLineStart {
            output.append(AttributedString("\n"))
            atLineStart = true
        }
    }

    private static let entities = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]

    static func decode(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "&", let end = text[index...].firstIndex(of: ";"),
                text.distance(from: index, to: end) <= 10
            {
                let name = String(text[text.index(after: index)..<end])
                var replacement = entities[name.lowercased()]
                if replacement == nil, name.hasPrefix("#") {
                    let digits = name.dropFirst()
                    let value = digits.lowercased().hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                    replacement = value.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                }
                if let replacement {
                    result += replacement
                    index = text.index(after: end)
                    continue
                }
            }
            result.append(text[index])
            index = text.index(after: index)
        }
        return result
    }
}
