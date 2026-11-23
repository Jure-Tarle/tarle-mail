import SwiftUI
import TMFeatures
import TMModel

/// The words and the tooltips of the message actions (plans/01 M4.1). An action the user may not run stays in the menu
/// and the toolbar, disabled, with the reason as its tooltip.
enum ActionPresentation {
    static func title(of action: MailAction) -> LocalizedStringKey {
        switch action {
        case .archive: "Archive"
        case .delete: "Delete"
        case .markSpam: "Mark as Spam"
        case .notSpam: "Not Spam"
        case .move: "Move"
        case .setFlagged(true): "Flag"
        case .setFlagged(false): "Remove Flag"
        case .setRead(true): "Mark as Read"
        case .setRead(false): "Mark as Unread"
        }
    }

    static func symbol(of action: MailAction) -> String {
        switch action {
        case .archive: "archivebox"
        case .delete: "trash"
        case .markSpam: "xmark.bin"
        case .notSpam: "tray.and.arrow.down"
        case .move: "folder"
        case .setFlagged(true): "flag"
        case .setFlagged(false): "flag.slash"
        case .setRead(true): "envelope.open"
        case .setRead(false): "envelope.badge"
        }
    }

    /// The name Edit > Undo shows.
    static func undoName(for action: MailAction) -> String {
        switch action {
        case .archive: String(localized: "Archive")
        case .delete: String(localized: "Delete")
        case .markSpam: String(localized: "Mark as Spam")
        case .notSpam: String(localized: "Not Spam")
        case .move: String(localized: "Move")
        case .setFlagged: String(localized: "Flag")
        case .setRead: String(localized: "Mark as Read")
        }
    }

    /// Why the action is disabled, in words for a tooltip.
    static func explanation(of reason: DisabledReason) -> String {
        switch reason {
        case .nothingSelected: String(localized: "Select a message first.")
        case .noPermission(let permission):
            permission == .readOnly
                ? String(localized: "Your access to this mailbox is read only.")
                : String(localized: "Your access to this mailbox does not allow this.")
        case .notAvailableHere: String(localized: "Not available in this list.")
        case .alreadyDone: String(localized: "Already done for the selected messages.")
        case .otherMailbox: String(localized: "Messages cannot move to another mailbox.")
        }
    }

    /// The tooltip of an action button: its name while it works, the reason while it does not.
    static func help(_ name: LocalizedStringKey, availability: ActionAvailability) -> Text {
        switch availability {
        case .enabled: Text(name)
        case .disabled(let reason): Text(verbatim: explanation(of: reason))
        }
    }
}

/// A button for one action on the selected messages: toolbar, menu bar and context menu use it, so they cannot disagree.
struct MailActionButton: View {
    let model: MailWindowModel?
    let action: MailAction
    var ids: Set<String>?
    var title: LocalizedStringKey?
    var identifier: String
    var shortcut: KeyboardShortcut?

    var body: some View {
        let availability = model?.availability(of: action, ids: ids) ?? .disabled(.nothingSelected)
        Button {
            model?.perform(action, ids: ids)
        } label: {
            Label(title ?? ActionPresentation.title(of: action), systemImage: ActionPresentation.symbol(of: action))
        }
        .keyboardShortcut(shortcut)
        .disabled(!availability.isEnabled)
        .help(ActionPresentation.help(title ?? ActionPresentation.title(of: action), availability: availability))
        .accessibilityIdentifier(identifier)
    }
}

/// "Move to" with the folders of the mailbox of the selected messages.
struct MoveMenu: View {
    let model: MailWindowModel?
    var ids: Set<String>?
    var identifier = "action.move"

    var body: some View {
        let targets = model?.moveTargets(ids: ids) ?? []
        Menu {
            ForEach(targets) { entry in
                let availability = model?.availability(of: .move(to: mailboxID(of: entry)), ids: ids) ?? .disabled(.nothingSelected)
                Button {
                    model?.perform(.move(to: mailboxID(of: entry)), ids: ids)
                } label: {
                    Label(entry.title, systemImage: entry.role == nil ? "folder" : "tray")
                }
                .disabled(!availability.isEnabled)
                .accessibilityIdentifier("\(identifier).\(entry.id)")
            }
        } label: {
            Label("Move", systemImage: "folder")
        }
        .disabled(targets.isEmpty)
        .help(targets.isEmpty ? Text(verbatim: ActionPresentation.explanation(of: .nothingSelected)) : Text("Move"))
        .accessibilityIdentifier(identifier)
    }

    private func mailboxID(of entry: SidebarEntry) -> String {
        if case .mailbox(let id) = entry.selection { id } else { entry.id }
    }
}

/// The actions of the Message menu and the context menu of the list.
struct MessageActionMenu: View {
    let model: MailWindowModel?
    var ids: Set<String>?

    var body: some View {
        MailActionButton(model: model, action: .archive, ids: ids, identifier: "action.archive")
        MailActionButton(model: model, action: .delete, ids: ids, identifier: "action.delete")
        MailActionButton(model: model, action: .markSpam, ids: ids, identifier: "action.spam")
        MailActionButton(model: model, action: .notSpam, ids: ids, identifier: "action.notSpam")
        MoveMenu(model: model, ids: ids)
        Divider()
        MailActionButton(model: model, action: model?.flagAction(ids: ids) ?? .setFlagged(true), ids: ids, identifier: "action.flag")
        MailActionButton(model: model, action: model?.readAction(ids: ids) ?? .setRead(true), ids: ids, identifier: "action.read")
        if let model, model.session?.features.extras == true {
            Divider()
            let title: LocalizedStringKey = model.isSnoozedList ? "Unsnooze" : "Snooze"
            Menu(title, systemImage: "moon.zzz") {
                SnoozeMenuItems(model: model, ids: ids)
            }
            .accessibilityIdentifier("action.snooze")
        }
    }
}
