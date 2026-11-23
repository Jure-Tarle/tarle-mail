import Foundation

/// Recipients and prefilled fields of a `mailto:` link.
public struct MailtoComponents: Equatable, Sendable {
    public var to: [String]
    public var cc: [String]
    public var bcc: [String]
    public var subject: String?
    public var body: String?

    public init(to: [String] = [], cc: [String] = [], bcc: [String] = [], subject: String? = nil, body: String? = nil) {
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.body = body
    }
}

public enum LinkDecision: Equatable, Sendable {
    /// Show the real target, then open it in the default browser.
    case openExternal(URL)
    /// Open the composer with these fields.
    case compose(MailtoComponents)
    /// Ask the user before dialing.
    case confirmCall(URL)
    /// Drop the navigation.
    case block
}

/// Decides what a navigation inside the mail view may do. Every navigation is cancelled by the web view;
/// this function only chooses what the app does instead.
public struct LinkPolicy: Sendable {
    /// `tel:` is only offered where the platform can place calls (iOS).
    public var allowsCalls: Bool

    public init(allowsCalls: Bool) {
        self.allowsCalls = allowsCalls
    }

    // Constant pattern, so compilation cannot fail.
    private static let phoneNumber = try! NSRegularExpression(pattern: #"^\+?[0-9 \-.(),;]+$"#)

    public func decide(url: URL) -> LinkDecision {
        let raw = url.absoluteString
        let cleaned = URLSafety.cleaned(raw)
        guard cleaned == raw, let scheme = URLSafety.scheme(of: cleaned) else { return .block }
        switch scheme {
        case "http", "https":
            guard let web = URLSafety.webURL(cleaned) else { return .block }
            return .openExternal(web)
        case "mailto":
            return Self.mailto(url).map(LinkDecision.compose) ?? .block
        case "tel":
            guard allowsCalls, Self.isDialable(url) else { return .block }
            return .confirmCall(url)
        default:
            return .block
        }
    }

    private static func isDialable(_ url: URL) -> Bool {
        guard let number = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath.removingPercentEncoding,
            !number.isEmpty
        else {
            return false
        }
        return phoneNumber.firstMatch(in: number, range: NSRange(number.startIndex..., in: number)) != nil
    }

    private static func mailto(_ url: URL) -> MailtoComponents? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var result = MailtoComponents(to: addresses(components.path), cc: [], bcc: [])
        for item in components.queryItems ?? [] {
            let value = item.value ?? ""
            switch item.name.lowercased() {
            case "to": result.to += addresses(value)
            case "cc": result.cc += addresses(value)
            case "bcc": result.bcc += addresses(value)
            case "subject": result.subject = singleLine(value)
            case "body": result.body = value
            default: break
            }
        }
        return result
    }

    /// Splits a comma separated address list and drops entries that could inject header lines.
    private static func addresses(_ list: String) -> [String] {
        list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { address in
            !address.isEmpty && !address.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
        }
    }

    private static func singleLine(_ value: String) -> String {
        String(String.UnicodeScalarView(value.unicodeScalars.map { $0.value < 0x20 || $0.value == 0x7F ? " " : $0 }))
    }
}
