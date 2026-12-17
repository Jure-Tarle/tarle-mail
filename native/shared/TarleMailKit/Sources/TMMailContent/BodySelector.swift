import TMModel

/// The body part chosen for display.
public enum MailBody: Equatable, Sendable {
    case html(String)
    case plainText(String)
    case empty
}

/// Picks `text/html` over `text/plain`; a part that is only whitespace counts as missing.
public enum BodySelector {
    public static func select(from email: EmailDetail) -> MailBody {
        if let html = email.htmlBody, !isBlank(html) {
            return .html(html)
        }
        if let text = email.textBody, !isBlank(text) {
            return .plainText(text)
        }
        return .empty
    }

    private static func isBlank(_ value: String) -> Bool {
        value.allSatisfy(\.isWhitespace)
    }
}
