import Foundation
import GRDB
import TMModel

/// An outbox item as stored, with the error of its last failed attempt.
public struct OutboxEntry: Hashable, Sendable, Identifiable {
    public var item: OutboxItem
    public var lastError: String?
    /// Opaque progress the outbox processor keeps between attempts, for example how far a send got.
    public var progress: String?

    public var id: UUID { item.id }

    public init(item: OutboxItem, lastError: String? = nil, progress: String? = nil) {
        self.item = item
        self.lastError = lastError
        self.progress = progress
    }
}

extension AccountStore {
    public func enqueue(_ item: OutboxItem) async throws {
        try await write { db, changes in
            try Self.insertOutbox(db, item, &changes)
        }
    }

    /// Items in the order they were created (ties in insertion order), optionally only those in `states`.
    public func outbox(states: Set<OutboxState>? = nil) async throws -> [OutboxEntry] {
        try await database.read { db in
            try Self.outboxEntries(db, states: states)
        }
    }

    /// Writes payload, attempts and state of `item` back; `createdAt` and with it the queue position stay.
    /// Returns false if the item is no longer queued.
    @discardableResult
    public func updateOutbox(_ item: OutboxItem, lastError: String? = nil) async throws -> Bool {
        try await write { db, changes in
            try db.execute(
                sql: "UPDATE outbox SET kind = ?, payload = ?, attempts = ?, state = ?, lastError = ? WHERE id = ?",
                arguments: [
                    item.kind.rawValue, try JSONColumn.encode(item.payload), item.attempts, item.state.rawValue, lastError,
                    item.id.uuidString,
                ])
            return Self.outboxChanged(db, &changes)
        }
    }

    public func deleteOutbox(id: UUID) async throws {
        try await write { db, changes in
            try db.execute(sql: "DELETE FROM outbox WHERE id = ?", arguments: [id.uuidString])
            _ = Self.outboxChanged(db, &changes)
        }
    }

    /// True if the last statement changed a row, which the outbox subscribers then hear about.
    static func outboxChanged(_ db: Database, _ changes: inout ChangeSet) -> Bool {
        guard db.changesCount > 0 else { return false }
        changes.outboxChanged()
        return true
    }

    static func insertOutbox(_ db: Database, _ item: OutboxItem, _ changes: inout ChangeSet) throws {
        changes.outboxChanged()
        try db.execute(
            sql: """
                INSERT INTO outbox (id, kind, payload, createdAt, attempts, state, lastError)
                VALUES (?, ?, ?, ?, ?, ?, NULL)
                """,
            arguments: [
                item.id.uuidString, item.kind.rawValue, try JSONColumn.encode(item.payload), item.createdAt.column,
                item.attempts, item.state.rawValue,
            ])
    }

    static func outboxEntries(_ db: Database, states: Set<OutboxState>?, id: UUID? = nil) throws -> [OutboxEntry] {
        let filter = id == nil ? "" : " WHERE id = ?"
        let arguments: StatementArguments = id.map { [$0.uuidString] } ?? []
        return try Row.fetchAll(db, sql: "SELECT * FROM outbox\(filter) ORDER BY createdAt, rowid", arguments: arguments)
            .compactMap { row in
                let state = OutboxState(rawValue: row["state"])
                guard let state, states?.contains(state) ?? true else { return nil }
                let item = OutboxItem(
                    id: UUID(uuidString: row["id"]) ?? UUID(), payload: try JSONColumn.decode(row["payload"]),
                    createdAt: Date(column: row["createdAt"]), attempts: row["attempts"], state: state)
                return OutboxEntry(item: item, lastError: row["lastError"], progress: row["progress"])
            }
    }
}
