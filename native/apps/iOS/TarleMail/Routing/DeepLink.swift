import Foundation
import TMFeatures
import TMModel

/// `tarlemail://account/<id>/mailbox/<id>[/email/<id>]` (plans/02 section 2). The ids are percent-encoded in the URL.
struct DeepLink: Equatable {
    var account: AccountID
    var selection: MailSelection
    var emailID: String?

    static let scheme = "tarlemail"

    static func parse(_ url: URL) -> DeepLink? {
        guard url.scheme?.lowercased() == scheme, url.host()?.lowercased() == "account" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 3 || parts.count == 5, parts[1] == "mailbox", !parts[0].isEmpty, !parts[2].isEmpty else { return nil }
        var emailID: String?
        if parts.count == 5 {
            guard parts[3] == "email", !parts[4].isEmpty else { return nil }
            emailID = parts[4]
        }
        return DeepLink(
            account: AccountID(rawValue: parts[0]), selection: MailSelection(routeKey: parts[2]) ?? .mailbox(parts[2]),
            emailID: emailID)
    }
}

/// Everything a link into the app can ask for: `tarlemail://account/...` opens a mailbox or message, `mailto:` and
/// `tarlemail://compose?to=&cc=&bcc=&subject=&body=` open the composer, `tarlemail://drive[/item/<id>]` opens Drive at
/// a folder or file (plans/02 section 2).
enum AppLink: Equatable {
    case mail(DeepLink)
    case compose(ComposeRequest.Kind)
    /// `itemID` nil opens the Drive tab as it is.
    case drive(itemID: String?)

    static func parse(_ url: URL) -> AppLink? {
        if let kind = ComposeLink.kind(for: url) { return .compose(kind) }
        if let link = DeepLink.parse(url) { return .mail(link) }
        guard url.scheme?.lowercased() == DeepLink.scheme, url.host()?.lowercased() == "drive" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        switch parts.count {
        case 0: return .drive(itemID: nil)
        case 2 where parts[0] == "item" && !parts[1].isEmpty: return .drive(itemID: parts[1])
        default: return nil
        }
    }
}

extension MailSelection {
    /// All Inboxes, or the inbox of one mailbox.
    var isInbox: Bool {
        switch self {
        case .allInboxes: return true
        case .mailbox(let id):
            if case .role(_, .inbox)? = MailboxRef(encoded: id) { return true }
            return false
        default: return false
        }
    }

    /// Stable text form for state restoration and deep links.
    var routeKey: String {
        switch self {
        case .allInboxes: "all-inboxes"
        case .flagged: "flagged"
        case .snoozed: "snoozed"
        case .scheduled: "scheduled"
        case .drafts: "drafts"
        case .sent: "sent"
        case .mailbox(let id): "mailbox:\(id)"
        }
    }

    init?(routeKey: String) {
        switch routeKey {
        case "all-inboxes": self = .allInboxes
        case "flagged": self = .flagged
        case "snoozed": self = .snoozed
        case "scheduled": self = .scheduled
        case "drafts": self = .drafts
        case "sent": self = .sent
        default:
            guard routeKey.hasPrefix("mailbox:"), routeKey.count > 8 else { return nil }
            self = .mailbox(String(routeKey.dropFirst(8)))
        }
    }
}
