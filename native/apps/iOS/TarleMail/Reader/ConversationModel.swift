import Foundation
import Observation
import TMFeatures
import TMModel
import TMSync

/// The messages of the thread of one opened message, oldest first, and the actions of the toolbar. The messages
/// themselves are rendered by one `ReaderModel` each.
@MainActor
@Observable
final class ConversationModel {
    enum State: Equatable {
        case loading
        case loaded
        case failed(LoadFailure)
    }

    enum Action {
        case archive, delete, markSpam, toggleRead, toggleFlag
    }

    let session: AccountSession
    let emailID: String
    private(set) var state: State = .loading
    private(set) var messages: [EmailSummary] = []
    /// Messages shown open. The opened one and the newest start open.
    var expanded: Set<String> = []
    /// Every message starts open (the reading preference), not only the opened and the newest one.
    var expandsAll = false
    private(set) var actionFailure: LoadFailure?
    private var didSetExpanded = false

    init(session: AccountSession, emailID: String) {
        self.session = session
        self.emailID = emailID
    }

    var subject: String {
        let text = messages.last?.subject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? String(localized: "(No subject)") : text
    }

    /// The message the user opened, as the actions' target for read and flag.
    var opened: EmailSummary? { messages.first { $0.id == emailID } ?? messages.last }

    // MARK: Loading

    /// Reads in a task of its own: SwiftUI cancels a view's task when the view goes away for a moment, and the
    /// cancelled read then showed as a failure.
    func load() async {
        await Task { await self.reload() }.value
    }

    /// Reads the thread from the cache again (after a sync pass or an action). An email the cache does not know, for
    /// example from a deep link, is fetched from the server.
    func reload() async {
        let store = session.services.store
        do {
            var found: [EmailSummary] = []
            if let email = try await store.email(id: emailID) {
                if let thread = try await store.thread(id: email.threadId) {
                    found = try await store.emails(ids: thread.emailIds)
                }
                if !found.contains(where: { $0.id == email.id }) { found.append(email) }
            } else {
                found = [try await session.services.backend.detail(emailId: emailID).summary]
            }
            messages = found.sorted { ($0.receivedAt, $0.id) < ($1.receivedAt, $1.id) }
            if !didSetExpanded {
                didSetExpanded = true
                expanded = expandsAll ? Set(messages.map(\.id)) : Set([emailID] + [messages.last?.id].compactMap { $0 })
            }
            state = .loaded
        } catch is CancellationError {
            // No failure: the next read fills the conversation.
        } catch {
            if messages.isEmpty { state = .failed(LoadFailure(error)) }
        }
    }

    // MARK: Actions

    func availability(of action: Action) async -> Bool {
        guard let email = opened, let capabilities = await capabilities(of: email) else { return false }
        switch action {
        case .archive, .markSpam: return capabilities.canMove
        case .delete: return capabilities.canDelete
        case .toggleRead: return capabilities.canMarkRead
        case .toggleFlag: return capabilities.canFlag
        }
    }

    /// Queues the action. Archive, delete and spam apply to every message of the conversation in the opened one's
    /// mailbox; read and flag to the opened message. Returns true when the conversation is gone from its mailbox.
    @discardableResult
    func perform(_ action: Action) async -> Bool {
        guard let email = opened, let mailboxId = email.mailboxIds.sorted().first,
            let capabilities = await capabilities(of: email)
        else { return false }
        let outbox = session.services.outbox
        let owner = MailboxRef.owner(of: mailboxId)
        do {
            switch action {
            case .archive, .markSpam:
                guard capabilities.canMove else { throw LoadFailure.forbidden }
                let role: SystemRole = action == .archive ? .archive : .junk
                for message in messages where message.mailboxIds.contains(mailboxId) {
                    _ = try await outbox.move(emailId: message.id, from: mailboxId, to: MailboxRef.role(mailboxId: owner, role: role).encoded)
                }
            case .delete:
                guard capabilities.canDelete else { throw LoadFailure.forbidden }
                for message in messages where message.mailboxIds.contains(mailboxId) {
                    _ = try await outbox.delete(emailId: message.id)
                }
            case .toggleRead:
                guard capabilities.canMarkRead else { throw LoadFailure.forbidden }
                let unread = email.isUnread
                _ = try await outbox.setKeywords(emailId: email.id, add: unread ? [.seen] : [], remove: unread ? [] : [.seen])
            case .toggleFlag:
                guard capabilities.canFlag else { throw LoadFailure.forbidden }
                let flagged = email.isFlagged
                _ = try await outbox.setKeywords(emailId: email.id, add: flagged ? [] : [.flagged], remove: flagged ? [.flagged] : [])
            }
        } catch {
            actionFailure = LoadFailure(error)
            return false
        }
        session.notifyChanged()
        await reload()
        return action == .archive || action == .delete || action == .markSpam
    }

    func dismissActionFailure() {
        actionFailure = nil
    }

    private func capabilities(of email: EmailSummary) async -> MailboxCapabilities? {
        guard let mailboxId = email.mailboxIds.sorted().first else { return nil }
        return await session.services.capabilities(ofMailbox: mailboxId)
    }
}
