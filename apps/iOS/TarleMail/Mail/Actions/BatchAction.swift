import Foundation
import TMFeatures
import TMModel

/// What the edit mode (and a swipe) did to some messages, with what is needed to take it back: where each message
/// was and which flags it had. Taking back queues the opposite change, so it follows the same outbox path.
struct BatchUndo {
    struct Origin {
        var id: String
        var mailboxId: String
        var wasUnread: Bool
        var wasFlagged: Bool
    }

    let action: MailAction
    let origins: [Origin]

    /// The text of the toast, or nil for an action that cannot be taken back (a permanent delete).
    func message(count: Int) -> String? {
        switch action {
        case .archive: String(localized: "\(count) archived")
        case .delete: String(localized: "\(count) deleted")
        case .markSpam: String(localized: "\(count) moved to Spam")
        case .notSpam: String(localized: "\(count) moved to Inbox")
        case .move: String(localized: "\(count) moved")
        case .setFlagged(let flagged): flagged ? String(localized: "\(count) flagged") : String(localized: "\(count) unflagged")
        case .setRead(let read): read ? String(localized: "\(count) marked as read") : String(localized: "\(count) marked as unread")
        }
    }

    /// Queues the opposite of the action for every message that was affected.
    @MainActor
    func undo(in session: AccountSession) async {
        let outbox = session.services.outbox
        for origin in origins {
            switch action {
            case .archive, .delete, .markSpam, .notSpam, .move:
                guard let current = currentMailbox(of: origin) else { continue }
                _ = try? await outbox.move(emailId: origin.id, from: current, to: origin.mailboxId)
            case .setFlagged(let flagged):
                guard flagged == !origin.wasFlagged else { continue }
                _ = try? await outbox.setKeywords(
                    emailId: origin.id, add: origin.wasFlagged ? [.flagged] : [], remove: origin.wasFlagged ? [] : [.flagged])
            case .setRead(let read):
                guard read == origin.wasUnread else { continue }
                _ = try? await outbox.setKeywords(
                    emailId: origin.id, add: origin.wasUnread ? [] : [.seen], remove: origin.wasUnread ? [.seen] : [])
            }
        }
        session.notifyChanged()
    }

    /// The mailbox the action moved the message to.
    private func currentMailbox(of origin: Origin) -> String? {
        let owner = MailboxRef.owner(of: origin.mailboxId)
        switch action {
        case .archive: return MailboxRef.role(mailboxId: owner, role: .archive).encoded
        case .delete: return MailboxRef.role(mailboxId: owner, role: .trash).encoded
        case .markSpam: return MailboxRef.role(mailboxId: owner, role: .junk).encoded
        case .notSpam: return MailboxRef.role(mailboxId: owner, role: .inbox).encoded
        case .move(let target): return target
        case .setFlagged, .setRead: return nil
        }
    }
}

extension MessageListModel {
    /// Runs `action` and returns what is needed to undo it. Nil when nothing happened or it cannot be undone.
    @MainActor
    func performUndoable(_ action: MailAction, ids: Set<String>) async -> BatchUndo? {
        guard availability(of: action, ids: ids).isEnabled else { return nil }
        let permanent = action == .delete && deleteIsPermanent(ids: ids)
        let origins = rows.filter { ids.contains($0.id) }.compactMap { row -> BatchUndo.Origin? in
            guard let mailboxId = row.mailboxId else { return nil }
            return BatchUndo.Origin(id: row.id, mailboxId: mailboxId, wasUnread: row.isUnread, wasFlagged: row.isFlagged)
        }
        await perform(action, ids: ids)
        return permanent || lastError != nil || origins.isEmpty ? nil : BatchUndo(action: action, origins: origins)
    }
}

enum MailActionRunner {
    /// Runs the action and, where it can be taken back, shows the Undo toast.
    @MainActor
    static func run(_ action: MailAction, ids: Set<String>, model: MessageListModel, toasts: ToastCenter) async {
        guard let undo = await model.performUndoable(action, ids: ids),
            let message = undo.message(count: undo.origins.count)
        else { return }
        toasts.show(
            Toast(message: message, actionTitle: "Undo") {
                Task {
                    await undo.undo(in: model.session)
                    await model.reload()
                }
            })
    }
}

extension MailboxRef {
    /// The Tarle Mail mailbox an id belongs to.
    static func owner(of encoded: String) -> String {
        MailboxRef(encoded: encoded)?.ownerMailboxId ?? encoded
    }
}
