import SwiftUI
import TMModel

extension MailboxPermission {
    /// The four levels of plans/01 M2.3, as the sidebar and the tooltips name them.
    var title: String {
        switch self {
        case .readOnly: String(localized: "Read only")
        case .sendOnBehalf: String(localized: "Send on behalf")
        case .sendAs: String(localized: "Send as")
        case .fullAccess: String(localized: "Full access")
        }
    }

    var explanation: String {
        switch self {
        case .readOnly: String(localized: "Read only: you can read this mailbox, but not change it or send from it.")
        case .sendOnBehalf: String(localized: "Send on behalf: you can send from this mailbox, shown as sent on its behalf.")
        case .sendAs: String(localized: "Send as: you can send from this mailbox as if you were its owner.")
        case .fullAccess: String(localized: "Full access: you can read, change and send, and manage this mailbox.")
        }
    }

    var symbol: String {
        switch self {
        case .readOnly: "eye"
        case .sendOnBehalf: "paperplane"
        case .sendAs: "person.crop.circle.badge.checkmark"
        case .fullAccess: "key"
        }
    }
}
