import Foundation
import GRDB
import TMModel

/// Everything one sync pass learned from the server, written together with the new sync states so the cache and the
/// states it was synced to never disagree (plans/03 section 7, S7).
public struct SyncBatch: Sendable {
    public var mailboxes: [Mailbox]
    /// When true, cached mailboxes missing from ``mailboxes`` are removed (full mailbox sync).
    public var replacesAllMailboxes: Bool
    public var deletedMailboxIds: [String]
    public var emails: [EmailSummary]
    public var deletedEmailIds: [String]
    public var threads: [ThreadSummary]
    public var deletedThreadIds: [String]
    /// When set, the cached identities become exactly these.
    public var identities: [Identity]?
    /// New JMAP states by key, for example `"Email"`.
    public var states: [String: String]

    public init(
        mailboxes: [Mailbox] = [], replacesAllMailboxes: Bool = false, deletedMailboxIds: [String] = [],
        emails: [EmailSummary] = [], deletedEmailIds: [String] = [], threads: [ThreadSummary] = [],
        deletedThreadIds: [String] = [], identities: [Identity]? = nil, states: [String: String] = [:]
    ) {
        self.mailboxes = mailboxes
        self.replacesAllMailboxes = replacesAllMailboxes
        self.deletedMailboxIds = deletedMailboxIds
        self.emails = emails
        self.deletedEmailIds = deletedEmailIds
        self.threads = threads
        self.deletedThreadIds = deletedThreadIds
        self.identities = identities
        self.states = states
    }
}

extension AccountStore {
    /// Applies `batch` and stores its states in one transaction. Queued outbox items are replayed on the written
    /// emails afterwards, so optimistic changes survive the sync; the outbox itself is not touched.
    public func apply(_ batch: SyncBatch) async throws {
        try await database.write { db in
            try Self.upsertMailboxes(db, batch.mailboxes)

            let deleted = Set(batch.deletedEmailIds)
            var emails: [String: EmailSummary] = [:]
            for email in batch.emails where !deleted.contains(email.id) { emails[email.id] = email }
            try Self.upsertEmails(db, Array(emails.values))
            try Self.deleteEmails(db, ids: batch.deletedEmailIds)

            // After the emails, so mail that moved out of a removed mailbox keeps its cached body.
            var removedMailboxes = batch.deletedMailboxIds
            if batch.replacesAllMailboxes {
                let kept = Set(batch.mailboxes.map(\.id))
                removedMailboxes += try String.fetchAll(db, sql: "SELECT id FROM mailbox").filter { !kept.contains($0) }
            }
            try Self.deleteMailboxes(db, ids: removedMailboxes)

            try Self.upsertThreads(db, batch.threads)
            try Self.deleteThreads(db, ids: batch.deletedThreadIds)

            if let identities = batch.identities {
                try db.execute(sql: "DELETE FROM identity")
                try Self.upsertIdentities(db, identities)
            }
            for (key, state) in batch.states {
                try Self.setSyncState(db, state, for: key)
            }
            try Self.replayQueued(db, emailIds: Set(emails.keys))
        }
    }

    /// The cached emails among `ids`, in no particular order.
    public func emails(ids: [String]) async throws -> [EmailSummary] {
        try await database.read { db in
            try chunks(of: ids).flatMap { chunk in
                try Row.fetchAll(
                    db, sql: EmailSummary.selectSQL + " WHERE email.id IN (\(placeholders(chunk.count)))",
                    arguments: StatementArguments(chunk)
                ).map(EmailSummary.init(row:))
            }
        }
    }

    /// Ids of every cached email.
    public func allEmailIds() async throws -> [String] {
        try await database.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM email ORDER BY id")
        }
    }

    /// Ids of every cached thread.
    public func allThreadIds() async throws -> [String] {
        try await database.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM thread ORDER BY id")
        }
    }

    /// How many cached emails `mailboxId` holds.
    public func emailCount(inMailbox mailboxId: String) async throws -> Int {
        try await database.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM email_mailbox WHERE mailboxId = ?", arguments: [mailboxId]) ?? 0
        }
    }
}
