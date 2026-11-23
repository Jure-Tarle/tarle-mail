import Foundation
import TMFeatures
import TMModel

/// What the three buttons of a mail notification do (plans/02 I7.3). Each one queues its change in the outbox of the
/// account, so it works without a connection and is sent as soon as there is one; the call waits for one outbox pass
/// so the change leaves while the system still gives the app time.
@MainActor
struct NotificationActionHandler {
    enum Outcome: Equatable {
        case done
        /// The account or the message is not known (signed out, or the mail was removed since).
        case notFound
        case notAllowed
    }

    let environment: AppEnvironment

    /// `userInfo` is the notification's, `text` the typed reply.
    func perform(action: String, userInfo: [String: String], text: String?) async -> Outcome {
        guard let account = userInfo[NotificationRoute.Key.account],
            let emailID = userInfo[NotificationRoute.Key.email],
            let session = environment.session(for: AccountID(rawValue: account))
        else { return .notFound }
        let store = session.services.store
        var email = try? await store.email(id: emailID)
        if email == nil {
            // A push can come before the sync does: fetch, then look again.
            await session.services.engine.sync()
            email = try? await store.email(id: emailID)
        }
        guard let email else { return .notFound }
        let outbox = session.services.outbox
        do {
            switch action {
            case NotificationRoute.Action.markRead:
                try await outbox.setKeywords(emailId: email.id, add: [.seen])
            case NotificationRoute.Action.archive:
                guard let from = Self.sourceMailbox(of: email, hint: userInfo[NotificationRoute.Key.mailbox]) else {
                    return .notFound
                }
                let capabilities = await session.services.capabilities(ofMailbox: from)
                guard capabilities.canMove else { return .notAllowed }
                let archive = MailboxRef.role(mailboxId: MailboxRef.owner(of: from), role: .archive).encoded
                try await outbox.move(emailId: email.id, from: from, to: archive)
            case NotificationRoute.Action.reply:
                guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .done }
                guard let draft = await Self.replyDraft(for: email, text: text, session: session) else { return .notFound }
                try await outbox.send(draft, undoDelay: .zero)
            default:
                return .done
            }
        } catch {
            return .notAllowed
        }
        await outbox.process()
        return .done
    }

    /// The mailbox the mail is in: the push's hint when the mail is still there, otherwise the first one it is in.
    static func sourceMailbox(of email: EmailSummary, hint: String?) -> String? {
        if let hint, email.mailboxIds.contains(hint) { return hint }
        return email.mailboxIds.sorted().first
    }

    /// The reply the notification's text field sends: to the sender (or Reply-To), `Re:` subject, the threading headers
    /// when the full message can be fetched, from the identity the mail was addressed to.
    static func replyDraft(for email: EmailSummary, text: String, session: AccountSession) async -> Draft? {
        let detail = (try? await session.services.backend.detail(emailId: email.id)) ?? EmailDetail(summary: email)
        let identities = (try? await session.services.store.identities()) ?? []
        return ReplyDraftBuilder.draft(
            for: detail, text: text, identities: identities, accountEmail: session.account.email, now: Date())
    }
}

/// The reply of the notification as a pure function: no quote and no signature, just what the user typed.
enum ReplyDraftBuilder {
    static func draft(
        for detail: EmailDetail, text: String, identities: [Identity], accountEmail: String, now: Date
    ) -> Draft? {
        let addressed = Set((detail.summary.to + detail.cc).map { $0.email.lowercased() })
        guard let identity = identities.first(where: { addressed.contains($0.email.lowercased()) }) ?? identities.first else { return nil }
        var own = Set(identities.map { $0.email.lowercased() })
        own.insert(accountEmail.lowercased())
        let recipients = ComposeBuilder.recipients(for: detail, replyAll: false, own: own)
        guard !recipients.to.isEmpty else { return nil }
        let threading = ComposeBuilder.threading(for: detail)
        let domain = identity.email.split(separator: "@").last.map(String.init) ?? "localhost"
        return Draft(
            identityId: identity.id, to: recipients.to, subject: ComposeBuilder.replySubject(detail.summary.subject),
            textBody: text, inReplyTo: threading.inReplyTo, references: threading.references,
            messageId: "\(UUID().uuidString)@\(domain)", updatedAt: now)
    }
}
