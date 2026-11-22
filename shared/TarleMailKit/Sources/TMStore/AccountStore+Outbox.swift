import Foundation
import GRDB
import TMModel

/// An outbox item as stored, with the error of its last failed attempt.
public struct OutboxEntry: Hashable, Sendable, Identifiable {
    public var item: OutboxItem
    public var lastError: String?

    public var id: UUID { item.id }

    public init(item: OutboxItem, lastError: String? = nil) {
        self.item = item
        self.lastError = lastError
    }
}

extension AccountStore {
    public func enqueue(_ item: OutboxItem) async throws {
        try await database.write { db in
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
    }

    /// Items in the order they were created (ties in insertion order), optionally only those in `states`.
    public func outbox(states: Set<OutboxState>? = nil) async throws -> [OutboxEntry] {
        try await database.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM outbox ORDER BY createdAt, rowid").compactMap { row in
                let state = OutboxState(rawValue: row["state"])
                guard let state, states?.contains(state) ?? true else { return nil }
                let item = OutboxItem(
                    id: UUID(uuidString: row["id"]) ?? UUID(), payload: try JSONColumn.decode(row["payload"]),
                    createdAt: Date(column: row["createdAt"]), attempts: row["attempts"], state: state)
                return OutboxEntry(item: item, lastError: row["lastError"])
            }
        }
    }

    /// Writes payload, attempts and state of `item` back; `createdAt` and with it the queue position stay.
    /// Returns false if the item is no longer queued.
    @discardableResult
    public func updateOutbox(_ item: OutboxItem, lastError: String? = nil) async throws -> Bool {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE outbox SET kind = ?, payload = ?, attempts = ?, state = ?, lastError = ? WHERE id = ?",
                arguments: [
                    item.kind.rawValue, try JSONColumn.encode(item.payload), item.attempts, item.state.rawValue, lastError,
                    item.id.uuidString,
                ])
            return db.changesCount > 0
        }
    }

    public func deleteOutbox(id: UUID) async throws {
        try await database.write { db in
            try db.execute(sql: "DELETE FROM outbox WHERE id = ?", arguments: [id.uuidString])
        }
    }
}
