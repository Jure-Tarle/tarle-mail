import Foundation
import SwiftSoup

/// Allowlist sanitizer for mail HTML. Only the `<body>` content of the input is kept; the document head, scripts,
/// stylesheets, frames, plugins, forms, SVG/MathML and every attribute outside the allowlist are removed.
///
/// The structural result is re-parsed and sanitized until it no longer changes, so a payload that only becomes
/// active after a second parse (mutation XSS) cannot survive.
public enum HTMLSanitizer {
    public struct Output: Equatable, Sendable {
        public var html: String
        /// True when active content or an unsafe URL or style declaration was removed.
        public var hasBlockedContent: Bool
    }

    private static let maxPasses = 4
    private static let maxDepth = 200
    /// SwiftSoup's tree builder is quadratic on unclosed nested formatting elements (`<font><div>` repeated: 2000
    /// tags take 0.25 s, 20000 take 26 s), so the input is bounded before it is parsed; input over a limit is
    /// shown as inert text.
    static let maxInputBytes = 2 * 1024 * 1024
    static let maxTagOpeners = 20_000
    static let maxUnclosedElements = 2_000

    private static let allowedTags: Set<String> = [
        "a", "abbr", "address", "article", "aside", "b", "bdi", "bdo", "big", "blockquote", "br", "caption", "center",
        "cite", "code", "col", "colgroup", "dd", "del", "dfn", "div", "dl", "dt", "em", "figcaption", "figure",
        "font", "footer", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "i", "img", "ins", "kbd", "li", "main",
        "mark", "nav", "ol", "p", "pre", "q", "s", "samp", "section", "small", "span", "strike", "strong", "sub",
        "sup", "table", "tbody", "td", "tfoot", "th", "thead", "tr", "tt", "u", "ul", "var", "wbr",
    ]

    /// Removed together with their content.
    private static let droppedTags: Set<String> = [
        "script", "style", "iframe", "frame", "frameset", "object", "embed", "applet", "noscript", "template", "svg",
        "math", "head", "title", "textarea", "select", "option", "optgroup", "datalist", "button", "input", "audio",
        "video", "source", "track", "canvas", "xmp", "plaintext", "noembed", "noframes", "link", "meta", "base",
        "portal", "dialog",
    ]

    /// Tags whose removal counts as blocked active content (a dropped `<style>` or `<title>` does not).
    private static let activeTags: Set<String> = [
        "script", "iframe", "frame", "frameset", "object", "embed", "applet", "noscript", "template", "svg", "math",
        "textarea", "select", "button", "input", "audio", "video", "source", "track", "canvas", "link", "base",
        "portal", "form",
    ]

    private static let globalAttributes: Set<String> = ["dir", "lang", "title", "style", "class", "align", "valign", "bgcolor"]
    private static let tagAttributes: [String: Set<String>] = [
        "a": ["href"],
        "img": ["src", "srcset", "alt", "width", "height", "border"],
        "table": ["width", "height", "border", "cellpadding", "cellspacing", "background"],
        "tr": ["background"],
        "td": ["colspan", "rowspan", "width", "height", "nowrap", "background"],
        "th": ["colspan", "rowspan", "width", "height", "nowrap", "background", "scope"],
        "col": ["span", "width"],
        "colgroup": ["span", "width"],
        "font": ["color", "face", "size"],
        "hr": ["width", "size", "noshade"],
        "ol": ["start", "type", "reversed"],
        "ul": ["type"],
        "li": ["value"],
    ]
    private static let dangerousAttributes: Set<String> = ["formaction", "srcdoc", "action", "ping", "xlink:href"]

    public static func sanitize(_ html: String) -> Output {
        guard isWithinLimits(html) else { return inertText(html) }
        var current = html
        var blocked = false
        for pass in 0..<maxPasses {
            guard let result = try? sanitizeOnce(current) else { break }
            blocked = blocked || result.hasBlockedContent
            if pass > 0, result.html == current {
                return Output(html: current, hasBlockedContent: blocked)
            }
            current = result.html
        }
        // Parsing failed or the markup never settled: show the source as inert text.
        return inertText(html)
    }

    private static func inertText(_ html: String) -> Output {
        Output(html: "<div>" + HTMLEscaping.escape(html) + "</div>", hasBlockedContent: true)
    }

    private static let voidTags: Set<String> = [
        "br", "wbr", "hr", "img", "input", "meta", "link", "col", "base", "area", "embed", "param", "source", "track",
    ]

    /// Size, tag count and a running estimate of unclosed elements, read without parsing: `<tag` raises the
    /// estimate, `</tag` lowers it, void tags such as `<br>` do not count (one per line in plain-text bodies).
    private static func isWithinLimits(_ html: String) -> Bool {
        let bytes = Array(html.utf8)
        guard bytes.count <= maxInputBytes else { return false }
        func isLetter(_ byte: UInt8) -> Bool { (byte | 0x20) >= 0x61 && (byte | 0x20) <= 0x7A }
        var openers = 0
        var unclosed = 0
        var index = 0
        while index + 1 < bytes.count {
            guard bytes[index] == 0x3C else {
                index += 1
                continue
            }
            let isClosing = bytes[index + 1] == 0x2F
            let start = index + (isClosing ? 2 : 1)
            guard start < bytes.count, isLetter(bytes[start]) else {
                index += 1
                continue
            }
            var end = start
            while end < bytes.count, end - start < 8, isLetter(bytes[end]) || (bytes[end] >= 0x30 && bytes[end] <= 0x39) {
                end += 1
            }
            index = end
            if isClosing {
                unclosed = max(0, unclosed - 1)
                continue
            }
            let name = String(decoding: bytes[start..<end].map { $0 | 0x20 }, as: UTF8.self)
            if voidTags.contains(name) { continue }
            openers += 1
            unclosed += 1
            if openers > maxTagOpeners || unclosed > maxUnclosedElements { return false }
        }
        return true
    }

    private struct Context {
        var blocked = false
    }

    private static func sanitizeOnce(_ html: String) throws -> Output {
        let document = try SwiftSoup.parse(html)
        _ = document.outputSettings().prettyPrint(pretty: false)
        var context = Context()
        if let head = document.head() {
            for child in head.children().array() where isBlockedActive(child) {
                context.blocked = true
            }
        }
        guard let body = document.body() else { return Output(html: "", hasBlockedContent: context.blocked) }
        if let attributes = body.getAttributes(), attributes.asList().contains(where: { isEventHandler($0.getKey()) }) {
            context.blocked = true
        }
        try sanitizeChildren(of: body, depth: 0, context: &context)
        return Output(html: try body.html(), hasBlockedContent: context.blocked)
    }

    private static func sanitizeChildren(of parent: Node, depth: Int, context: inout Context) throws {
        for child in parent.getChildNodes() {
            if child is TextNode { continue }
            guard let element = child as? Element else {
                try child.remove()  // comments, doctypes, processing instructions
                continue
            }
            try sanitizeElement(element, depth: depth, context: &context)
        }
    }

    private static func sanitizeElement(_ element: Element, depth: Int, context: inout Context) throws {
        let tag = element.tagName().lowercased()
        if depth >= maxDepth {
            context.blocked = true
            try element.remove()
        } else if droppedTags.contains(tag) {
            if isBlockedActive(element) { context.blocked = true }
            try element.remove()
        } else if allowedTags.contains(tag) {
            try filterAttributes(of: element, tag: tag, context: &context)
            try sanitizeChildren(of: element, depth: depth + 1, context: &context)
        } else {
            // Unknown or presentation-only wrapper (html, form, label, o:p, ...): keep the text, lose the tag.
            if activeTags.contains(tag) { context.blocked = true }
            try sanitizeChildren(of: element, depth: depth + 1, context: &context)
            try element.unwrap()
        }
    }

    private static func isBlockedActive(_ element: Element) -> Bool {
        let tag = element.tagName().lowercased()
        if tag == "meta" { return element.hasAttr("http-equiv") }
        return activeTags.contains(tag)
    }

    private static func isEventHandler(_ name: String) -> Bool {
        name.lowercased().hasPrefix("on")
    }

    private static func filterAttributes(of element: Element, tag: String, context: inout Context) throws {
        let allowed = globalAttributes.union(tagAttributes[tag] ?? [])
        let attributes = element.getAttributes()?.asList() ?? []
        for attribute in attributes {
            let name = attribute.getKey().lowercased()
            let value = attribute.getValue()
            var replacement: String?
            if allowed.contains(name) {
                replacement = try filteredValue(name: name, value: value, tag: tag, context: &context)
            } else if isEventHandler(name) || dangerousAttributes.contains(name) {
                context.blocked = true
            }
            if let replacement {
                if replacement != value { _ = try element.attr(attribute.getKey(), replacement) }
            } else {
                _ = try element.removeAttr(attribute.getKey())
            }
        }
        if tag == "a" {
            _ = try element.attr("rel", "noopener noreferrer")
        }
    }

    /// The value to keep for an allowlisted attribute, or nil to drop the attribute.
    private static func filteredValue(name: String, value: String, tag: String, context: inout Context) throws -> String? {
        switch name {
        case "style":
            let result = InlineStyleFilter.filter(value)
            if result.droppedDeclarations > 0 { context.blocked = true }
            return result.style.isEmpty ? nil : result.style
        case "class":
            let kept = value.split(whereSeparator: \.isWhitespace).filter { QuoteDetector.recognizedClasses.contains(String($0)) }
            return kept.isEmpty ? nil : kept.joined(separator: " ")
        case "href":
            return hrefValue(value, context: &context)
        case "src":
            return imageSourceValue(value, context: &context)
        case "srcset":
            return srcsetValue(value)
        case "background":
            let cleaned = URLSafety.cleaned(value)
            if URLSafety.webURL(cleaned) != nil { return cleaned }
            if URLSafety.scheme(of: cleaned) != nil { context.blocked = true }
            return nil
        default:
            return value
        }
    }

    private static func hrefValue(_ value: String, context: inout Context) -> String? {
        let cleaned = URLSafety.cleaned(value)
        switch URLSafety.scheme(of: cleaned) {
        case "http", "https":
            return URLSafety.webURL(cleaned) == nil ? nil : cleaned
        case "mailto", "tel":
            return cleaned
        case nil:
            return nil  // relative references have no base to resolve against
        default:
            context.blocked = true
            return nil
        }
    }

    private static func imageSourceValue(_ value: String, context: inout Context) -> String? {
        let cleaned = URLSafety.cleaned(value)
        switch URLSafety.scheme(of: cleaned) {
        case "http", "https":
            return URLSafety.webURL(cleaned) == nil ? nil : cleaned
        case "cid":
            return cleaned.count > "cid:".count ? cleaned : nil
        case "data":
            if isAllowedDataImage(cleaned) { return cleaned }
            context.blocked = true
            return nil
        case nil:
            return nil
        default:
            context.blocked = true
            return nil
        }
    }

    private static func isAllowedDataImage(_ cleaned: String) -> Bool {
        let lowered = cleaned.prefix(40).lowercased()
        guard let prefix = ["data:image/png;base64,", "data:image/gif;base64,", "data:image/jpeg;base64,", "data:image/webp;base64,"]
            .first(where: { lowered.hasPrefix($0) })
        else { return false }
        return cleaned.dropFirst(prefix.count).unicodeScalars.allSatisfy {
            ("A"..."Z").contains($0) || ("a"..."z").contains($0) || ("0"..."9").contains($0) || "+/=".unicodeScalars.contains($0)
        }
    }

    /// Keeps only `url descriptor` candidates with an http(s) URL and a plain `1x` / `100w` descriptor.
    private static func srcsetValue(_ value: String) -> String? {
        let candidates: [String] = value.split(separator: ",").compactMap { candidate in
            let parts = candidate.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let first = parts.first, parts.count <= 2 else { return nil }
            let url = URLSafety.cleaned(first)
            guard URLSafety.webURL(url) != nil else { return nil }
            if parts.count == 2 {
                let descriptor = parts[1]
                guard let unit = descriptor.last, "wx".contains(unit),
                    descriptor.dropLast().allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") })
                else { return nil }
                return url + " " + descriptor
            }
            return url
        }
        return candidates.isEmpty ? nil : candidates.joined(separator: ", ")
    }
}
