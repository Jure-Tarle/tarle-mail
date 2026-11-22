import Foundation
import GRDB
import TMModel

/// Position in a mailbox listing: emails sort by `receivedAt`, then `id`, both descending.
public struct EmailCursor: Hashable, Sendable {
    public var receivedAt: Date
    public var id: String

    public init(receivedAt: Date, id: String) {
        self.receivedAt = receivedAt
        self.id = id
    }

    public init(_ email: EmailSummary) {
        self.init(receivedAt: email.receivedAt, id: email.id)
    }
}

/// Fetched body of one email plus the metadata that only comes with it.
public struct EmailBody: Hashable, Sendable {
    public var emailId: String
    public var text: String?
    public var html: String?
    public var cc: [EmailAddress]
    public var attachments: [Attachment]
    public var fetchedAt: Date

    public init(
        emailId: String, text: String? = nil, html: String? = nil, cc: [EmailAddress] = [],
        attachments: [Attachment] = [], fetchedAt: Date
    ) {
        self.emailId = emailId
        self.text = text
        self.html = html
        self.cc = cc
        self.attachments = attachments
        self.fetchedAt = fetchedAt
    }
}

extension AccountStore {
    // MARK: Mailboxes

    public func upsertMailboxes(_ mailboxes: [Mailbox]) async throws {
        try await write { db, changes in
            try Self.upsertMailboxes(db, mailboxes, &changes)
        }
    }

    /// Removes the mailboxes and their cache: emails that were only in these mailboxes go too.
    public func deleteMailboxes(ids: [String]) async throws {
        try await write { db, changes in
            try Self.deleteMailboxes(db, ids: ids, &changes)
        }
    }

    static func upsertMailboxes(_ db: Database, _ mailboxes: [Mailbox], _ changes: inout ChangeSet) throws {
        if !mailboxes.isEmpty { changes.mailboxRecordsChanged(mailboxes.map(\.id)) }
        for mailbox in mailboxes {
            try db.execute(
                sql: """
                    INSERT INTO mailbox (id, name, parentId, role, sortOrder, totalEmails, unreadEmails, myRights)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET name = excluded.name, parentId = excluded.parentId,
                        role = excluded.role, sortOrder = excluded.sortOrder, totalEmails = excluded.totalEmails,
                        unreadEmails = excluded.unreadEmails, myRights = excluded.myRights
                    """,
                arguments: [
                    mailbox.id, mailbox.name, mailbox.parentId, mailbox.role?.rawValue, mailbox.sortOrder,
                    mailbox.totalEmails, mailbox.unreadEmails, try JSONColumn.encode(mailbox.myRights),
                ]
            )
        }
    }

    static func deleteMailboxes(_ db: Database, ids: [String], _ changes: inout ChangeSet) throws {
        for chunk in chunks(of: ids) {
            let arguments = StatementArguments(chunk)
            let emailIds = try String.fetchAll(
                db, sql: "SELECT emailId FROM email_mailbox WHERE mailboxId IN (\(placeholders(chunk.count)))",
                arguments: arguments)
            if !emailIds.isEmpty { changes.emailsChanged(in: chunk) }
            try db.execute(sql: "DELETE FROM email_mailbox WHERE mailboxId IN (\(placeholders(chunk.count)))", arguments: arguments)
            try deleteOrphanedEmails(db, among: emailIds, &changes)
            try db.execute(sql: "DELETE FROM mailbox WHERE id IN (\(placeholders(chunk.count)))", arguments: arguments)
            if db.changesCount > 0 { changes.mailboxRecordsChanged(chunk) }
        }
    }

    public func mailboxes() async throws -> [Mailbox] {
        try await database.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM mailbox ORDER BY sortOrder, name, id").map(Mailbox.init(row:))
        }
    }

    // MARK: Emails

    /// Inserts or updates email headers and their mailbox membership. A cached body is kept.
    public func upsertEmails(_ emails: [EmailSummary]) async throws {
        guard !emails.isEmpty else { return }
        try await write { db, changes in
            try Self.upsertEmails(db, emails, &changes)
        }
    }

    static func upsertEmails(_ db: Database, _ emails: [EmailSummary], _ changes: inout ChangeSet) throws {
        for email in emails {
            try db.execute(
                sql: """
                    INSERT INTO email (id, threadId, keywords, fromAddresses, toAddresses, subject, sentAt, receivedAt,
                                       preview, hasAttachment, size)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET threadId = excluded.threadId, keywords = excluded.keywords,
                        fromAddresses = excluded.fromAddresses, toAddresses = excluded.toAddresses,
                        subject = excluded.subject, sentAt = excluded.sentAt, receivedAt = excluded.receivedAt,
                        preview = excluded.preview, hasAttachment = excluded.hasAttachment, size = excluded.size
                    """,
                arguments: [
                    email.id, email.threadId, try JSONColumn.encode(email.keywords.sorted { $0.rawValue < $1.rawValue }),
                    try JSONColumn.encode(email.from), try JSONColumn.encode(email.to), email.subject,
                    email.sentAt?.column, email.receivedAt.column, email.preview, email.hasAttachment, email.size,
                ]
            )
            changes.emailsChanged(in: try String.fetchAll(
                db, sql: "SELECT mailboxId FROM email_mailbox WHERE emailId = ?", arguments: [email.id]))
            changes.emailsChanged(in: email.mailboxIds)
            try db.execute(sql: "DELETE FROM email_mailbox WHERE emailId = ?", arguments: [email.id])
            for mailboxId in email.mailboxIds.sorted() {
                try db.execute(
                    sql: "INSERT INTO email_mailbox (emailId, mailboxId, receivedAt) VALUES (?, ?, ?)",
                    arguments: [email.id, mailboxId, email.receivedAt.column])
            }
            try db.execute(sql: "DELETE FROM email_keyword WHERE emailId = ?", arguments: [email.id])
            for keyword in email.keywords.sorted(by: { $0.rawValue < $1.rawValue }) {
                try db.execute(
                    sql: "INSERT INTO email_keyword (emailId, keyword, receivedAt) VALUES (?, ?, ?)",
                    arguments: [email.id, keyword.rawValue, email.receivedAt.column])
            }
        }
        try reindex(db, emailIds: emails.map(\.id))
    }

    public func deleteEmails(ids: [String]) async throws {
        try await write { db, changes in
            try Self.deleteEmails(db, ids: ids, &changes)
        }
    }

    public func email(id: String) async throws -> EmailSummary? {
        try await database.read { db in
            try Row.fetchOne(db, sql: EmailSummary.selectSQL + " WHERE email.id = ?", arguments: [id])
                .map(EmailSummary.init(row:))
        }
    }

    /// One page of a mailbox, newest first.
    public func emails(inMailbox mailboxId: String, limit: Int, offset: Int = 0) async throws -> [EmailSummary] {
        try await database.read { db in
            try Row.fetchAll(
                db, sql: Self.pageSQL(after: nil) + " LIMIT ? OFFSET ?",
                arguments: [mailboxId, limit, offset]
            ).map(EmailSummary.init(row:))
        }
    }

    /// The page that follows `cursor` (the last email of the previous page); `nil` starts at the newest email.
    public func emails(inMailbox mailboxId: String, before cursor: EmailCursor?, limit: Int) async throws -> [EmailSummary] {
        try await database.read { db in
            var arguments: StatementArguments = [mailboxId]
            if let cursor {
                arguments += [cursor.receivedAt.column, cursor.receivedAt.column, cursor.id]
            }
            arguments += [limit]
            return try Row.fetchAll(db, sql: Self.pageSQL(after: cursor) + " LIMIT ?", arguments: arguments)
                .map(EmailSummary.init(row:))
        }
    }

    private static func pageSQL(after cursor: EmailCursor?) -> String {
        EmailSummary.selectSQL + """
             JOIN email_mailbox ON email_mailbox.emailId = email.id AND email_mailbox.mailboxId = ?
            \(cursor == nil ? "" : "WHERE (email_mailbox.receivedAt < ? OR (email_mailbox.receivedAt = ? AND email.id < ?))")
            ORDER BY email_mailbox.receivedAt DESC, email.id DESC
            """
    }

    // MARK: Bodies

    /// Stores the fetched body, its attachment metadata and the cc list, and makes the text searchable.
    public func storeBody(_ body: EmailBody) async throws {
        try await database.write { db in
            try db.execute(
                sql: """
                    INSERT INTO email_body (emailId, html, text, fetchedAt) VALUES (?, ?, ?, ?)
                    ON CONFLICT(emailId) DO UPDATE SET html = excluded.html, text = excluded.text,
                        fetchedAt = excluded.fetchedAt
                    """,
                arguments: [body.emailId, body.html, body.text, body.fetchedAt.column])
            try db.execute(
                sql: "UPDATE email SET ccAddresses = ? WHERE id = ?",
                arguments: [try JSONColumn.encode(body.cc), body.emailId])
            try db.execute(sql: "DELETE FROM attachment_meta WHERE emailId = ?", arguments: [body.emailId])
            for (position, attachment) in body.attachments.enumerated() {
                try db.execute(
                    sql: """
                        INSERT INTO attachment_meta (emailId, position, blobId, name, type, size, cid, isInline)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        body.emailId, position, attachment.blobId.encoded, attachment.name, attachment.type,
                        attachment.size, attachment.cid, attachment.isInline,
                    ])
            }
            try Self.reindex(db, emailIds: [body.emailId])
        }
    }

    public func body(emailId: String) async throws -> EmailBody? {
        try await database.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT email_body.html, email_body.text, email_body.fetchedAt, email.ccAddresses
                    FROM email_body JOIN email ON email.id = email_body.emailId WHERE email_body.emailId = ?
                    """,
                arguments: [emailId])
            else { return nil }
            let attachments = try Row.fetchAll(
                db, sql: "SELECT * FROM attachment_meta WHERE emailId = ? ORDER BY position", arguments: [emailId]
            ).map { row in
                guard let blobId = BlobRef(encoded: row["blobId"]) else {
                    throw DatabaseError(message: "Malformed blob id in database")
                }
                return Attachment(
                    blobId: blobId, name: row["name"], type: row["type"], size: row["size"], cid: row["cid"],
                    isInline: row["isInline"])
            }
            return EmailBody(
                emailId: emailId, text: row["text"], html: row["html"], cc: try JSONColumn.decode(row["ccAddresses"]),
                attachments: attachments, fetchedAt: Date(column: row["fetchedAt"]))
        }
    }

    // MARK: Shared deletion

    /// Removes emails with their index entries. Cascades remove memberships, keywords, bodies and attachments.
    static func deleteEmails(_ db: Database, ids: [String], _ changes: inout ChangeSet) throws {
        for chunk in chunks(of: ids) {
            let list = placeholders(chunk.count)
            let mailboxIds = try String.fetchAll(
                db, sql: "SELECT DISTINCT mailboxId FROM email_mailbox WHERE emailId IN (\(list))",
                arguments: StatementArguments(chunk))
            try db.execute(
                sql: "DELETE FROM email_fts WHERE rowid IN (SELECT rowid FROM email WHERE id IN (\(list)))",
                arguments: StatementArguments(chunk))
            try db.execute(sql: "DELETE FROM email WHERE id IN (\(list))", arguments: StatementArguments(chunk))
            if db.changesCount > 0 { changes.emailsChanged(in: mailboxIds) }
        }
    }

    /// Removes those of `ids` that no mailbox contains any more.
    static func deleteOrphanedEmails(_ db: Database, among ids: [String], _ changes: inout ChangeSet) throws {
        for chunk in chunks(of: ids) {
            let orphans = try String.fetchAll(
                db,
                sql: """
                    SELECT id FROM email WHERE id IN (\(placeholders(chunk.count)))
                    AND NOT EXISTS (SELECT 1 FROM email_mailbox WHERE emailId = email.id)
                    """,
                arguments: StatementArguments(chunk))
            try deleteEmails(db, ids: orphans, &changes)
        }
    }
}
