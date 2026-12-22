import GRDB

enum Schema {
    /// Append new migrations; never edit a released one.
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: """
                CREATE TABLE mailbox (
                    id TEXT PRIMARY KEY NOT NULL,
                    name TEXT NOT NULL,
                    parentId TEXT,
                    role TEXT,
                    sortOrder INTEGER NOT NULL,
                    totalEmails INTEGER NOT NULL,
                    unreadEmails INTEGER NOT NULL,
                    myRights TEXT NOT NULL
                );

                CREATE TABLE email (
                    id TEXT PRIMARY KEY NOT NULL,
                    threadId TEXT NOT NULL,
                    keywords TEXT NOT NULL,
                    fromAddresses TEXT NOT NULL,
                    toAddresses TEXT NOT NULL,
                    ccAddresses TEXT NOT NULL DEFAULT '[]',
                    subject TEXT,
                    sentAt REAL,
                    receivedAt REAL NOT NULL,
                    preview TEXT NOT NULL,
                    hasAttachment INTEGER NOT NULL,
                    size INTEGER NOT NULL
                );
                CREATE INDEX email_thread ON email(threadId);

                -- receivedAt is copied here so a mailbox page is one index range scan.
                CREATE TABLE email_mailbox (
                    emailId TEXT NOT NULL REFERENCES email(id) ON DELETE CASCADE,
                    mailboxId TEXT NOT NULL,
                    receivedAt REAL NOT NULL,
                    PRIMARY KEY (emailId, mailboxId)
                ) WITHOUT ROWID;
                CREATE INDEX email_mailbox_page ON email_mailbox(mailboxId, receivedAt DESC, emailId DESC);

                CREATE TABLE email_body (
                    emailId TEXT PRIMARY KEY NOT NULL REFERENCES email(id) ON DELETE CASCADE,
                    html TEXT,
                    text TEXT,
                    fetchedAt REAL NOT NULL
                );

                CREATE TABLE attachment_meta (
                    emailId TEXT NOT NULL REFERENCES email(id) ON DELETE CASCADE,
                    position INTEGER NOT NULL,
                    blobId TEXT NOT NULL,
                    name TEXT,
                    type TEXT NOT NULL,
                    size INTEGER NOT NULL,
                    cid TEXT,
                    isInline INTEGER NOT NULL,
                    PRIMARY KEY (emailId, position)
                ) WITHOUT ROWID;

                CREATE TABLE thread (
                    id TEXT PRIMARY KEY NOT NULL,
                    emailIds TEXT NOT NULL,
                    subject TEXT,
                    participants TEXT NOT NULL,
                    latestReceivedAt REAL NOT NULL,
                    unreadCount INTEGER NOT NULL,
                    hasAttachment INTEGER NOT NULL
                );

                CREATE TABLE identity (
                    id TEXT PRIMARY KEY NOT NULL,
                    name TEXT NOT NULL,
                    email TEXT NOT NULL,
                    replyTo TEXT,
                    bcc TEXT,
                    textSignature TEXT NOT NULL,
                    htmlSignature TEXT NOT NULL,
                    mayDelete INTEGER NOT NULL
                );

                CREATE TABLE sync_state (
                    key TEXT PRIMARY KEY NOT NULL,
                    state TEXT NOT NULL
                );

                -- Order is createdAt, then insertion order (rowid).
                CREATE TABLE outbox (
                    id TEXT PRIMARY KEY NOT NULL,
                    kind TEXT NOT NULL,
                    payload TEXT NOT NULL,
                    createdAt REAL NOT NULL,
                    attempts INTEGER NOT NULL,
                    state TEXT NOT NULL,
                    lastError TEXT
                );
                CREATE INDEX outbox_order ON outbox(createdAt);

                -- Rowids equal email.rowid; kept in sync by AccountStore (see SearchIndex.swift).
                CREATE VIRTUAL TABLE email_fts USING fts5(
                    "from", "to", subject, preview, body,
                    tokenize = 'unicode61 remove_diacritics 2',
                    prefix = '2 3 4'
                );
                """)
        }
        migrator.registerMigration("v2") { db in
            // Opaque per-item progress of the outbox processor, for example how far a send got.
            try db.execute(sql: "ALTER TABLE outbox ADD COLUMN progress TEXT")
        }
        migrator.registerMigration("v3") { db in
            // One row per keyword of an email, so "all flagged" and "unread in this mailbox" are index scans instead of a
            // walk over the JSON in email.keywords, which stays the stored truth. receivedAt is copied for the page order,
            // like in email_mailbox. A row is only touched when its email is written, usually 0 to 3 small rows; the
            // primary key (emailId, keyword) serves the NOT EXISTS lookup, the second index the unified keyword page.
            try db.execute(sql: """
                CREATE TABLE email_keyword (
                    emailId TEXT NOT NULL REFERENCES email(id) ON DELETE CASCADE,
                    keyword TEXT NOT NULL,
                    receivedAt REAL NOT NULL,
                    PRIMARY KEY (emailId, keyword)
                ) WITHOUT ROWID;
                CREATE INDEX email_keyword_page ON email_keyword(keyword, receivedAt DESC, emailId DESC);

                INSERT INTO email_keyword (emailId, keyword, receivedAt)
                SELECT email.id, keyword.value, email.receivedAt FROM email, json_each(email.keywords) AS keyword
                WHERE keyword.type = 'text';
                """)
        }
        migrator.registerMigration("v4") { db in
            // The storage limits had emptied folders and left paging past the mail they dropped. Without sync states the
            // next pass is a full one, which loads the first pages again, and paging starts over.
            try db.execute(sql: "DELETE FROM sync_state")
        }
        return migrator
    }
}
