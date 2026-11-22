import Foundation
import GRDB
import TMModel

extension AccountStore {
    // MARK: Sync states

    /// The JMAP state string stored under `key`, for example `"Email"` or `"Mailbox"`.
    public func syncState(for key: String) async throws -> String? {
        try await database.read { db in
            try String.fetchOne(db, sql: "SELECT state FROM sync_state WHERE key = ?", arguments: [key])
        }
    }

    /// Stores `state`; `nil` forgets it, which makes the next sync a full one.
    public func setSyncState(_ state: String?, for key: String) async throws {
        try await database.write { db in
            try Self.setSyncState(db, state, for: key)
        }
    }

    static func setSyncState(_ db: Database, _ state: String?, for key: String) throws {
        if let state {
            try db.execute(
                sql: "INSERT INTO sync_state (key, state) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET state = excluded.state",
                arguments: [key, state])
        } else {
            try db.execute(sql: "DELETE FROM sync_state WHERE key = ?", arguments: [key])
        }
    }

    // MARK: Threads

    public func upsertThreads(_ threads: [ThreadSummary]) async throws {
        try await write { db, changes in
            try Self.upsertThreads(db, threads, &changes)
        }
    }

    public func deleteThreads(ids: [String]) async throws {
        try await write { db, changes in
            try Self.deleteThreads(db, ids: ids, &changes)
        }
    }

    public func thread(id: String) async throws -> ThreadSummary? {
        try await database.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM thread WHERE id = ?", arguments: [id]).map(ThreadSummary.init(row:))
        }
    }

    static func upsertThreads(_ db: Database, _ threads: [ThreadSummary], _ changes: inout ChangeSet) throws {
        if !threads.isEmpty { changes.threadsChanged() }
        for thread in threads {
            try db.execute(
                sql: """
                    INSERT INTO thread (id, emailIds, subject, participants, latestReceivedAt, unreadCount, hasAttachment)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET emailIds = excluded.emailIds, subject = excluded.subject,
                        participants = excluded.participants, latestReceivedAt = excluded.latestReceivedAt,
                        unreadCount = excluded.unreadCount, hasAttachment = excluded.hasAttachment
                    """,
                arguments: [
                    thread.id, try JSONColumn.encode(thread.emailIds), thread.subject,
                    try JSONColumn.encode(thread.participants), thread.latestReceivedAt.column, thread.unreadCount,
                    thread.hasAttachment,
                ])
        }
    }

    static func deleteThreads(_ db: Database, ids: [String], _ changes: inout ChangeSet) throws {
        for chunk in chunks(of: ids) {
            try db.execute(sql: "DELETE FROM thread WHERE id IN (\(placeholders(chunk.count)))", arguments: StatementArguments(chunk))
            if db.changesCount > 0 { changes.threadsChanged() }
        }
    }

    // MARK: Identities

    public func upsertIdentities(_ identities: [Identity]) async throws {
        try await write { db, changes in
            try Self.upsertIdentities(db, identities, &changes)
        }
    }

    public func deleteIdentities(ids: [IdentityID]) async throws {
        try await write { db, changes in
            for chunk in chunks(of: ids.map(\.encoded)) {
                try db.execute(sql: "DELETE FROM identity WHERE id IN (\(placeholders(chunk.count)))", arguments: StatementArguments(chunk))
                if db.changesCount > 0 { changes.identitiesChanged() }
            }
        }
    }

    public func identities() async throws -> [Identity] {
        try await database.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM identity ORDER BY id").map(Identity.init(row:))
        }
    }

    static func upsertIdentities(_ db: Database, _ identities: [Identity], _ changes: inout ChangeSet) throws {
        if !identities.isEmpty { changes.identitiesChanged() }
        for identity in identities {
            try db.execute(
                sql: """
                    INSERT INTO identity (id, name, email, replyTo, bcc, textSignature, htmlSignature, mayDelete)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET name = excluded.name, email = excluded.email,
                        replyTo = excluded.replyTo, bcc = excluded.bcc, textSignature = excluded.textSignature,
                        htmlSignature = excluded.htmlSignature, mayDelete = excluded.mayDelete
                    """,
                arguments: [
                    identity.id.encoded, identity.name, identity.email, try identity.replyTo.map(JSONColumn.encode),
                    try identity.bcc.map(JSONColumn.encode), identity.textSignature, identity.htmlSignature,
                    identity.mayDelete,
                ])
        }
    }
}
