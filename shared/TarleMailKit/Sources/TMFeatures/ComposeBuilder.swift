import Foundation
import TMMailContent
import TMModel

/// What a reply, reply all or forward starts from: recipients, subject, threading headers and the quoted original.
/// Pure functions, so the header rules are testable without a session.
public enum ComposeBuilder {
    public struct Recipients: Equatable, Sendable {
        public var to: [EmailAddress]
        public var cc: [EmailAddress]
    }

    public struct Threading: Equatable, Sendable {
        /// `Message-ID` of the original, without angle brackets.
        public var inReplyTo: [String]
        /// The original's `References` followed by its `Message-ID`, each once.
        public var references: [String]
    }

    // MARK: Subject

    /// `Re: ` unless the subject already starts with a reply prefix (`Re:`, `AW:`, `SV:`).
    public static func replySubject(_ original: String?) -> String {
        prefixed("Re: ", original, existing: #"^\s*(re|aw|sv)\s*:"#)
    }

    /// `Fwd: ` unless the subject already starts with a forward prefix (`Fwd:`, `Fw:`, `WG:`).
    public static func forwardSubject(_ original: String?) -> String {
        prefixed("Fwd: ", original, existing: #"^\s*(fwd?|wg)\s*:"#)
    }

    private static func prefixed(_ prefix: String, _ original: String?, existing: String) -> String {
        let subject = original?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if subject.range(of: existing, options: [.regularExpression, .caseInsensitive]) != nil { return subject }
        return prefix + subject
    }

    // MARK: Recipients and threading

    /// Reply goes to `Reply-To`, else the sender. Replying to one's own message goes to its recipients again.
    /// Reply all adds the original's other recipients in Cc. `own` are the user's addresses (lowercased); they are
    /// never addressed.
    public static func recipients(for detail: EmailDetail, replyAll: Bool, own: Set<String>) -> Recipients {
        func foreign(_ addresses: [EmailAddress]) -> [EmailAddress] {
            addresses.filter { !own.contains($0.email.lowercased()) }
        }
        let sender = detail.replyTo.isEmpty ? detail.summary.from : detail.replyTo
        let sentByUser = detail.summary.from.contains { own.contains($0.email.lowercased()) }
        var to = sentByUser ? detail.summary.to : foreign(sender)
        if to.isEmpty { to = sender }
        to = unique(to)
        guard replyAll else { return Recipients(to: to, cc: []) }
        let taken = Set(to.map { $0.email.lowercased() })
        let cc = unique(foreign(detail.summary.to + detail.cc)).filter { !taken.contains($0.email.lowercased()) }
        return Recipients(to: to, cc: cc)
    }

    public static func threading(for detail: EmailDetail) -> Threading {
        guard let messageId = detail.messageId.first else {
            return Threading(inReplyTo: [], references: detail.references)
        }
        var references = detail.references
        if !references.contains(messageId) { references.append(messageId) }
        return Threading(inReplyTo: [messageId], references: references)
    }

    static func unique(_ addresses: [EmailAddress]) -> [EmailAddress] {
        var seen: Set<String> = []
        return addresses.filter { seen.insert($0.email.lowercased()).inserted }
    }

    // MARK: Quoting

    /// `On <date>, <sender> wrote:`
    public static func attribution(for detail: EmailDetail, date: (Date) -> String) -> String {
        let sender = detail.summary.from.first?.displayName ?? ""
        return String(localized: "On \(date(detail.summary.sentAt ?? detail.summary.receivedAt)), \(sender) wrote:")
    }

    /// Attribution line plus the original as a block quote. The original is sanitized: a reply never carries
    /// scripts, forms or unsafe URLs along.
    public static func quoteHTML(for detail: EmailDetail, date: (Date) -> String) -> String {
        "<p>\(escape(attribution(for: detail, date: date)))</p><blockquote type=\"cite\">\(originalHTML(detail))</blockquote>"
    }

    /// The same as plain text, every line prefixed with `> `.
    public static func quoteText(for detail: EmailDetail, date: (Date) -> String) -> String {
        let quoted = originalText(detail).split(separator: "\n", omittingEmptySubsequences: false)
            .map { "> \($0)" }.joined(separator: "\n")
        return attribution(for: detail, date: date) + "\n" + quoted
    }

    public static func forwardHTML(for detail: EmailDetail, date: (Date) -> String) -> String {
        let lines = forwardHeaderLines(for: detail, date: date).map(escape).joined(separator: "<br>")
        return "<p>\(lines)</p>\(originalHTML(detail))"
    }

    public static func forwardText(for detail: EmailDetail, date: (Date) -> String) -> String {
        forwardHeaderLines(for: detail, date: date).joined(separator: "\n") + "\n\n" + originalText(detail)
    }

    private static func forwardHeaderLines(for detail: EmailDetail, date: (Date) -> String) -> [String] {
        func list(_ addresses: [EmailAddress]) -> String { addresses.map(\.formatted).joined(separator: ", ") }
        var lines = [
            String(localized: "---------- Forwarded message ----------"),
            String(localized: "From: \(list(detail.summary.from))"),
            String(localized: "Date: \(date(detail.summary.sentAt ?? detail.summary.receivedAt))"),
            String(localized: "Subject: \(detail.summary.subject ?? "")"),
            String(localized: "To: \(list(detail.summary.to))"),
        ]
        if !detail.cc.isEmpty { lines.append(String(localized: "Cc: \(list(detail.cc))")) }
        return lines
    }

    private static func originalHTML(_ detail: EmailDetail) -> String {
        switch BodySelector.select(from: detail) {
        case .html(let html): HTMLSanitizer.sanitize(html).html
        case .plainText(let text): escape(text).replacingOccurrences(of: "\n", with: "<br>")
        case .empty: ""
        }
    }

    private static func originalText(_ detail: EmailDetail) -> String {
        if let text = detail.textBody, !text.allSatisfy(\.isWhitespace) { return text }
        return detail.summary.preview
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: Signature

    /// The signature as a marked block: `-- ` separator, then the identity's HTML signature (sanitized) or its text
    /// signature escaped. Empty when the identity has none.
    public static func signatureHTML(for identity: Identity) -> String {
        let body: String
        if !identity.htmlSignature.allSatisfy(\.isWhitespace) {
            body = HTMLSanitizer.sanitize(identity.htmlSignature).html
        } else if !identity.textSignature.allSatisfy(\.isWhitespace) {
            body = escape(identity.textSignature).replacingOccurrences(of: "\n", with: "<br>")
        } else {
            return ""
        }
        return "<div data-tm-signature=\"1\">-- <br>\(body)</div>"
    }

    public static func signatureText(for identity: Identity) -> String {
        guard !identity.textSignature.allSatisfy(\.isWhitespace) else { return "" }
        return "-- \n" + identity.textSignature
    }
}
