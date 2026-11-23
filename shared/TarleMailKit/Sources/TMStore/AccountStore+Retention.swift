import Foundation
import GRDB

extension AccountStore {
    /// Drops cached mail from `mailboxId` that is older than `keepDays` or beyond the newest `maxCount`.
    /// An email that other mailboxes still hold stays cached. Returns how many emails left the mailbox.
    @discardableResult
    public func prune(
        mailboxId: String, keepDays: Int = RetentionPolicy.platformDefault.keepDays,
        maxCount: Int = RetentionPolicy.platformDefault.maxCount, now: Date = Date()
    ) async throws -> Int {
        let cutoff = now.addingTimeInterval(-Double(max(keepDays, 0)) * 86_400).column
        let limit = max(maxCount, 0)
        return try await write { db, changes in
            let kept = """
                SELECT emailId FROM email_mailbox WHERE mailboxId = ? AND receivedAt >= ?
                ORDER BY receivedAt DESC, emailId DESC LIMIT ?
                """
            let arguments: StatementArguments = [mailboxId, mailboxId, cutoff, limit]
            let removed = try String.fetchAll(
                db, sql: "SELECT emailId FROM email_mailbox WHERE mailboxId = ? AND emailId NOT IN (\(kept))",
                arguments: arguments)
            try db.execute(
                sql: "DELETE FROM email_mailbox WHERE mailboxId = ? AND emailId NOT IN (\(kept))", arguments: arguments)
            if !removed.isEmpty { changes.emailsChanged(in: [mailboxId]) }
            try Self.deleteOrphanedEmails(db, among: removed, &changes)
            return removed.count
        }
    }

    /// Empties the cache in one transaction: emails with their bodies, attachments, keywords and search entries,
    /// threads, mailboxes, identities and every sync state, so the next sync pass is a full one. The outbox, with the
    /// drafts waiting in it, and the account stay; they exist nowhere else.
    public func wipeCache() async throws {
        try await write { db, changes in
            let mailboxIds = try String.fetchAll(db, sql: "SELECT id FROM mailbox")
            let emailMailboxIds = try String.fetchAll(db, sql: "SELECT DISTINCT mailboxId FROM email_mailbox")
            try db.execute(sql: "DELETE FROM email_fts")
            try db.execute(sql: "DELETE FROM email")
            if db.changesCount > 0 { changes.emailsChanged(in: emailMailboxIds) }
            try db.execute(sql: "DELETE FROM thread")
            if db.changesCount > 0 { changes.threadsChanged() }
            try db.execute(sql: "DELETE FROM mailbox")
            if db.changesCount > 0 { changes.mailboxRecordsChanged(mailboxIds) }
            try db.execute(sql: "DELETE FROM identity")
            if db.changesCount > 0 { changes.identitiesChanged() }
            try db.execute(sql: "DELETE FROM sync_state")
        }
    }
}
