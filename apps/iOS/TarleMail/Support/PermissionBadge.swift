import SwiftUI
import TMDesign
import TMModel

extension MailboxPermission {
    var title: LocalizedStringResource {
        switch self {
        case .readOnly: "Read only"
        case .sendOnBehalf: "Send on behalf"
        case .sendAs: "Send as"
        case .fullAccess: "Full access"
        }
    }

    var systemImage: String {
        switch self {
        case .readOnly: "eye"
        case .sendOnBehalf: "paperplane"
        case .sendAs: "paperplane.fill"
        case .fullAccess: "checkmark.shield"
        }
    }
}

/// The right the user has on a shared mailbox, as a symbol with its name.
struct PermissionBadge: View {
    let permission: MailboxPermission

    var body: some View {
        Label(String(localized: permission.title), systemImage: permission.systemImage)
            .font(.caption)
            .foregroundStyle(TMColor.secondaryLabel)
            .labelStyle(.titleAndIcon)
    }
}
