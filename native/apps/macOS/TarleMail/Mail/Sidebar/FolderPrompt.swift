import Foundation
import TMFeatures
import TMModel

/// A folder action the sidebar asks the user about (plans/01 M4.2).
enum FolderPrompt: Equatable, Identifiable {
    case create(mailboxID: String, parent: SidebarEntry?)
    case rename(SidebarEntry)
    case delete(SidebarEntry)

    var id: String {
        switch self {
        case .create(let mailboxID, let parent): "create.\(mailboxID).\(parent?.id ?? "")"
        case .rename(let entry): "rename.\(entry.id)"
        case .delete(let entry): "delete.\(entry.id)"
        }
    }

    /// Create and rename ask for a name; delete asks for confirmation.
    var asksForName: Bool {
        if case .delete = self { false } else { true }
    }
}

extension MailWindowModel {
    /// Reports the outcome of a folder action: nothing on success, an alert text on failure.
    func report(folderAction succeeded: Bool, failure: LoadFailure?) {
        guard !succeeded else { return }
        folderFailureMessage = switch failure {
        case .forbidden: String(localized: "Managing folders needs full access to this mailbox.")
        case let failure?: failure.message
        case nil: String(localized: "The folder action failed.")
        }
    }

    /// The mailbox "New Folder…" of the Mailbox menu creates in: that of the open folder, else the first one.
    private var newFolderOwner: String? {
        if case .mailbox(let id)? = selection, let ref = MailboxRef(encoded: id) { return ref.ownerMailboxId }
        return mailboxes?.groups.first?.id
    }

    /// Whether the user may create folders there (`full_access`).
    var canCreateFolder: Bool {
        guard let owner = newFolderOwner else { return false }
        return mailboxes?.canManageFolders(in: owner) == true
    }

    func beginNewFolder() {
        guard canCreateFolder, let owner = newFolderOwner else { return }
        folderPrompt = .create(mailboxID: owner, parent: nil)
    }
}
