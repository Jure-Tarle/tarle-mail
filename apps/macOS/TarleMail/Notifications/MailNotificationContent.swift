import Foundation
import TMModel

/// What a notification for new mail says and carries (plans/01 M7.3). Pure data, so the text can be tested without the
/// notification center.
struct MailNotificationContent: Equatable {
    static let categoryIdentifier = "tarle.newMail"
    static let summaryCategoryIdentifier = "tarle.newMailSummary"

    /// Keys of `userInfo`.
    enum Key {
        static let account = "accountId"
        static let email = "emailId"
        static let messageID = "messageId"
    }

    var identifier: String
    var title: String
    var subtitle: String
    var body: String
    /// Notifications of one Tarle Mail mailbox stack together.
    var threadIdentifier: String
    var categoryIdentifier: String
    var userInfo: [String: String]

    /// The longest preview line shown; the system truncates further.
    static let previewLimit = 240

    /// One message. With `showsPreview` off, sender, subject and text stay out: the notification only says that mail
    /// arrived and where.
    static func make(for email: EmailSummary, account: Account, mailboxId: String, showsPreview: Bool) -> MailNotificationContent {
        let info = [Key.account: account.id.rawValue, Key.email: email.id, Key.messageID: email.id]
        let identifier = identifier(account: account.id, messageID: email.id)
        guard showsPreview else {
            return MailNotificationContent(
                identifier: identifier, title: String(localized: "New message"), subtitle: "", body: account.email,
                threadIdentifier: "\(account.id.rawValue)/\(mailboxId)", categoryIdentifier: categoryIdentifier, userInfo: info)
        }
        let subject = email.subject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return MailNotificationContent(
            identifier: identifier, title: sender(of: email), subtitle: subject.isEmpty ? String(localized: "(No subject)") : subject,
            body: String(email.preview.trimmingCharacters(in: .whitespacesAndNewlines).prefix(previewLimit)),
            threadIdentifier: "\(account.id.rawValue)/\(mailboxId)", categoryIdentifier: categoryIdentifier, userInfo: info)
    }

    /// Many messages at once (after a long offline phase): one notification, no actions on a single message.
    static func summary(count: Int, account: Account, mailboxId: String) -> MailNotificationContent {
        MailNotificationContent(
            identifier: "mail.\(account.id.rawValue).summary.\(UUID().uuidString)",
            title: String(localized: "\(count) new messages"), subtitle: "", body: account.email,
            threadIdentifier: "\(account.id.rawValue)/\(mailboxId)", categoryIdentifier: summaryCategoryIdentifier,
            userInfo: [Key.account: account.id.rawValue])
    }

    /// Stable per message, so posting it twice replaces instead of stacking.
    static func identifier(account: AccountID, messageID: String) -> String {
        "mail.\(account.rawValue).\(messageID)"
    }

    private static func sender(of email: EmailSummary) -> String {
        guard let from = email.from.first else { return String(localized: "Unknown sender") }
        if let name = from.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        return from.email
    }
}
