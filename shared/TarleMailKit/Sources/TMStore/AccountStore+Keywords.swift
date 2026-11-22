import Foundation
import GRDB
import TMModel

extension AccountStore {
    /// One page of the emails that carry `keyword`, from every mailbox, newest first (the unified Flagged view). An
    /// email in several mailboxes is listed once. `cursor` is the last email of the previous page; `nil` starts at the
    /// newest.
    public func emails(withKeyword keyword: Keyword, limit: Int, before cursor: EmailCursor? = nil) async throws -> [EmailSummary] {
        try await database.read { db in
            var arguments: StatementArguments = [keyword.rawValue]
            if let cursor {
                arguments += [cursor.receivedAt.column, cursor.receivedAt.column, cursor.id]
            }
            arguments += [limit]
            return try Row.fetchAll(
                db,
                sql: EmailSummary.selectSQL + """
                     JOIN email_keyword ON email_keyword.emailId = email.id AND email_keyword.keyword = ?
                    \(cursor == nil ? "" : "WHERE (email_keyword.receivedAt < ? OR (email_keyword.receivedAt = ? AND email_keyword.emailId < ?))")
                    ORDER BY email_keyword.receivedAt DESC, email_keyword.emailId DESC LIMIT ?
                    """,
                arguments: arguments
            ).map(EmailSummary.init(row:))
        }
    }

    /// One page of `mailboxId` without the emails that carry `keyword` (unread: without `$seen`), newest first.
    public func emails(
        withoutKeyword keyword: Keyword, inMailbox mailboxId: String, limit: Int, before cursor: EmailCursor? = nil
    ) async throws -> [EmailSummary] {
        try await database.read { db in
            var arguments: StatementArguments = [mailboxId, keyword.rawValue]
            if let cursor {
                arguments += [cursor.receivedAt.column, cursor.receivedAt.column, cursor.id]
            }
            arguments += [limit]
            return try Row.fetchAll(
                db,
                sql: EmailSummary.selectSQL + """
                     JOIN email_mailbox ON email_mailbox.emailId = email.id AND email_mailbox.mailboxId = ?
                    WHERE NOT EXISTS (SELECT 1 FROM email_keyword WHERE emailId = email.id AND keyword = ?)
                    \(cursor == nil ? "" : "AND (email_mailbox.receivedAt < ? OR (email_mailbox.receivedAt = ? AND email.id < ?))")
                    ORDER BY email_mailbox.receivedAt DESC, email.id DESC LIMIT ?
                    """,
                arguments: arguments
            ).map(EmailSummary.init(row:))
        }
    }
}
