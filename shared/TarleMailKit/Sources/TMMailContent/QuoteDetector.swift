import Foundation
import SwiftSoup

/// Wraps quoted replies in `<details class="tm-quote">`, which collapses without script (JavaScript is off in the
/// mail view). Recognised: `<blockquote>`, Gmail/Yahoo/Proton quote containers and an "On ... wrote:" line directly
/// before a quote.
enum QuoteDetector {
    static let markerClass = "tm-quote"
    static let toggleClass = "tm-quote-toggle"

    /// Author classes the sanitizer keeps so this detector can see them after sanitizing.
    static let recognizedClasses: Set<String> = ["gmail_quote", "gmail_quote_container", "yahoo_quoted", "protonmail_quote", "moz-cite-prefix", "gmail_attr"]
    private static let quoteClasses: Set<String> = ["gmail_quote", "gmail_quote_container", "yahoo_quoted", "protonmail_quote"]
    private static let attributionClasses: Set<String> = ["moz-cite-prefix", "gmail_attr"]

    // Constant pattern, so compilation cannot fail.
    private static let attribution = try! NSRegularExpression(
        pattern: #"^(on|am|le|el|il|em|op|dne|dana)\s.{3,300}?\s(?:(?:wrote|a écrit|escribió|ha scritto|escreveu|napisao|napisala)(?:\s+je)?|(?:schrieb|schreef)\s.{0,200}?)\s*:$"#,
        options: [.caseInsensitive])

    /// Returns the number of quote blocks that were wrapped. Mails that consist only of a quote stay expanded.
    static func wrapQuotes(in body: Element, toggleLabel: String) throws -> Int {
        var roots: [Element] = []
        var rootIDs = Set<ObjectIdentifier>()
        for element in try body.getAllElements().array() where element !== body && isQuote(element) {
            if !hasAncestor(of: element, in: rootIDs, below: body) {
                roots.append(element)
                rootIDs.insert(ObjectIdentifier(element))
            }
        }

        var excluded = rootIDs
        var attributions: [ObjectIdentifier: Element] = [:]
        for root in roots {
            if let previous = try root.previousElementSibling(), try isAttribution(previous) {
                attributions[ObjectIdentifier(root)] = previous
                excluded.insert(ObjectIdentifier(previous))
            }
        }
        guard !roots.isEmpty, hasContent(in: body, excluding: excluded) else { return 0 }

        for root in roots {
            let details = Element(try Tag.valueOf("details"), "")
            _ = try details.addClass(markerClass)
            let summary = try details.appendElement("summary")
            _ = try summary.addClass(toggleClass)
            _ = try summary.text(toggleLabel)
            _ = try root.before(details)
            if let attribution = attributions[ObjectIdentifier(root)] {
                _ = try details.appendChild(attribution)
            }
            _ = try details.appendChild(root)
        }
        return roots.count
    }

    private static func isQuote(_ element: Element) -> Bool {
        element.tagName().lowercased() == "blockquote" || quoteClasses.contains(where: element.hasClass)
    }

    private static func hasAncestor(of element: Element, in ids: Set<ObjectIdentifier>, below body: Element) -> Bool {
        var parent = element.parent()
        while let node = parent, node !== body {
            if ids.contains(ObjectIdentifier(node)) { return true }
            parent = node.parent()
        }
        return false
    }

    private static func isAttribution(_ element: Element) throws -> Bool {
        if attributionClasses.contains(where: element.hasClass) { return true }
        guard try element.getElementsByTag("blockquote").isEmpty() else { return false }
        let text = try element.text()
        guard text.count <= 400 else { return false }
        return attribution.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// True if text or an image remains outside the excluded nodes.
    private static func hasContent(in node: Node, excluding excluded: Set<ObjectIdentifier>) -> Bool {
        for child in node.getChildNodes() where !excluded.contains(ObjectIdentifier(child)) {
            if let text = child as? TextNode {
                if !text.isBlank() { return true }
            } else if let element = child as? Element {
                if element.tagName().lowercased() == "img" || hasContent(in: element, excluding: excluded) { return true }
            }
        }
        return false
    }
}
