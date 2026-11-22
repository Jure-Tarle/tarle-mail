import Foundation

/// Turns a `text/plain` body into escaped HTML with linkified http(s) URLs and preserved line breaks.
enum PlainTextConverter {
    // The pattern is a constant, so compilation cannot fail.
    private static let urlPattern = try! NSRegularExpression(pattern: #"https?://[^\s<>"' ]+"#, options: [.caseInsensitive])
    private static let trailingPunctuation = Set<Character>([".", ",", ";", ":", "!", "?", ")", "]", "}", "*", "_"])

    static func html(from text: String) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let source = normalized as NSString
        var result = #"<div style="white-space: pre-wrap; word-wrap: break-word">"#
        var cursor = 0
        for match in urlPattern.matches(in: normalized, range: NSRange(location: 0, length: source.length)) {
            let candidate = trimmed(source.substring(with: match.range))
            guard let url = URL(string: candidate), url.host?.isEmpty == false else { continue }
            result += escapeText(source.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            let escaped = HTMLEscaping.escape(candidate)
            result += #"<a href=""# + escaped + #"">"# + escaped + "</a>"
            cursor = match.range.location + (candidate as NSString).length
        }
        result += escapeText(source.substring(from: cursor))
        return result + "</div>"
    }

    private static func escapeText(_ text: String) -> String {
        HTMLEscaping.escape(text).replacingOccurrences(of: "\n", with: "<br>")
    }

    /// Drops trailing punctuation, keeping a closing parenthesis when the URL itself opened one.
    private static func trimmed(_ url: String) -> String {
        var characters = Array(url)
        while let last = characters.last, trailingPunctuation.contains(last) {
            if last == ")", characters.filter({ $0 == "(" }).count >= characters.filter({ $0 == ")" }).count { break }
            characters.removeLast()
        }
        return String(characters)
    }
}
