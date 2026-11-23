import Foundation

/// What a mail notification carries so that a tap or an action finds the message again (plans/02 I7.3). The app and
/// the Notification Service Extension compile this file both: one definition of the identifiers and of the link.
enum NotificationRoute {
    /// The category of every mail notification; the app registers the actions below for it.
    static let category = "tm.mail"

    enum Action {
        static let archive = "tm.mail.archive"
        static let markRead = "tm.mail.read"
        static let reply = "tm.mail.reply"
    }

    /// Keys of the notification's `userInfo` (string values only, so the content stays plain property-list data).
    enum Key {
        static let account = "tmAccount"
        static let mailbox = "tmMailbox"
        static let email = "tmEmail"
        static let link = "tmLink"
    }

    private static let segmentAllowed: CharacterSet = {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return allowed
    }()

    /// `tarlemail://account/<id>/mailbox/<id>[/email/<id>]`, the deep link of plans/02 section 2.
    static func link(account: String, mailbox: String, email: String?) -> URL? {
        func segment(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? text }
        var path = "/\(segment(account))/mailbox/\(segment(mailbox))"
        if let email { path += "/email/\(segment(email))" }
        var components = URLComponents()
        components.scheme = "tarlemail"
        components.host = "account"
        components.percentEncodedPath = path
        return components.url
    }

    static func userInfo(account: String, mailbox: String, email: String?) -> [String: String] {
        var info = [Key.account: account, Key.mailbox: mailbox]
        if let email { info[Key.email] = email }
        if let url = link(account: account, mailbox: mailbox, email: email) { info[Key.link] = url.absoluteString }
        return info
    }
}

/// A notification before it is handed to the system: what the extension sets on the incoming push and what the app
/// posts as a local one.
struct NotificationContent: Equatable {
    var title: String
    var body: String
    /// Notifications of one mailbox are grouped by this (`thread-id`).
    var threadIdentifier: String
    var userInfo: [String: String]
    /// The id the dedupe is keyed on; nil when the push carried no preview.
    var messageID: String?
}
