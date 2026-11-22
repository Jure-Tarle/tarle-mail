import Foundation
import GRDB
import TMModel

// Optimistic changes (plans/03 section 5, rules 1 and 2): a queued mutation shows in the cache at once, and every write
// of server data replays the mutations that are still queued, so a sync never makes a pending change flicker back.
// Every replayed effect is idempotent, because a mutation in flight may already be part of the server data.

extension AccountStore {
    /// Queues `item` and applies its effect to the cached mail in the same transaction.
    public func enqueueApplyingLocally(_ item: OutboxItem) async throws {
        try await write { db, changes in
            try Self.insertOutbox(db, item, &changes)
            try Self.applyLocalEffect(db, item.payload, &changes)
        }
    }

    /// Moves a pending item to `inFlight` and counts the attempt. Nil when the item is no longer pending, for example
    /// because the user cancelled it; cancelling and claiming exclude each other.
    public func claimOutbox(id: UUID) async throws -> OutboxEntry? {
        try await write { db, changes in
            try db.execute(
                sql: "UPDATE outbox SET state = ?, attempts = attempts + 1 WHERE id = ? AND state = ?",
                arguments: [OutboxState.inFlight.rawValue, id.uuidString, OutboxState.pending.rawValue])
            guard Self.outboxChanged(db, &changes) else { return nil }
            return try Self.outboxEntries(db, states: nil, id: id).first
        }
    }

    /// Puts an item back to `pending`, for example after a transient error. Returns false if it is gone.
    @discardableResult
    public func requeueOutbox(id: UUID, lastError: String?) async throws -> Bool {
        try await write { db, changes in
            try db.execute(
                sql: "UPDATE outbox SET state = ?, lastError = ? WHERE id = ?",
                arguments: [OutboxState.pending.rawValue, lastError, id.uuidString])
            return Self.outboxChanged(db, &changes)
        }
    }

    /// Stores the processor's progress of `id`. Returns false if the item is gone.
    @discardableResult
    public func setOutboxProgress(_ progress: String?, id: UUID) async throws -> Bool {
        try await write { db, changes in
            try db.execute(sql: "UPDATE outbox SET progress = ? WHERE id = ?", arguments: [progress, id.uuidString])
            return Self.outboxChanged(db, &changes)
        }
    }

    /// Replaces the payload of a queued item, for example to carry a server draft id over to a later save.
    /// Only `pending` items change. Returns false otherwise.
    @discardableResult
    public func updatePendingOutboxPayload(_ payload: OutboxPayload, id: UUID) async throws -> Bool {
        try await write { db, changes in
            try db.execute(
                sql: "UPDATE outbox SET kind = ?, payload = ? WHERE id = ? AND state = ?",
                arguments: [
                    OutboxItem(payload: payload, createdAt: Date()).kind.rawValue, try JSONColumn.encode(payload),
                    id.uuidString, OutboxState.pending.rawValue,
                ])
            return Self.outboxChanged(db, &changes)
        }
    }

    /// Removes `id` if it has not started: still pending and without progress. Returns the removed item, or nil when
    /// it is in flight, has reached the server before, failed or is gone.
    public func cancelPendingOutbox(id: UUID) async throws -> OutboxItem? {
        try await write { db, changes in
            guard let entry = try Self.outboxEntries(db, states: [.pending], id: id).first, entry.progress == nil
            else { return nil }
            try db.execute(sql: "DELETE FROM outbox WHERE id = ?", arguments: [id.uuidString])
            changes.outboxChanged()
            return entry.item
        }
    }

    /// After a restart nothing is in flight any more: those items become `pending` again; their progress stays.
    @discardableResult
    public func resetInFlightOutbox() async throws -> Int {
        try await write { db, changes in
            try db.execute(
                sql: "UPDATE outbox SET state = ? WHERE state = ?",
                arguments: [OutboxState.pending.rawValue, OutboxState.inFlight.rawValue])
            _ = Self.outboxChanged(db, &changes)
            return db.changesCount
        }
    }

    /// Marks `id` failed and rolls its optimistic effect back in one transaction: `refreshed` (the server's current
    /// version of the affected emails) replaces the cache, `missingEmailIds` leave it, then the items still queued
    /// are replayed on top.
    public func failOutbox(
        id: UUID, lastError: String, progress: String?, refreshed: [EmailSummary], missingEmailIds: [String]
    ) async throws {
        try await write { db, changes in
            try db.execute(
                sql: "UPDATE outbox SET state = ?, lastError = ?, progress = ? WHERE id = ?",
                arguments: [OutboxState.failed.rawValue, lastError, progress, id.uuidString])
            _ = Self.outboxChanged(db, &changes)
            try Self.restore(db, refreshed: refreshed, missingEmailIds: missingEmailIds, &changes)
        }
    }

    /// Writes the server's version of some emails and replays the queued items on top, in one transaction.
    public func restoreEmails(_ refreshed: [EmailSummary], missingEmailIds: [String]) async throws {
        try await write { db, changes in
            try Self.restore(db, refreshed: refreshed, missingEmailIds: missingEmailIds, &changes)
        }
    }

    static func restore(
        _ db: Database, refreshed: [EmailSummary], missingEmailIds: [String], _ changes: inout ChangeSet
    ) throws {
        try upsertEmails(db, refreshed, &changes)
        try deleteEmails(db, ids: missingEmailIds, &changes)
        try replayQueued(db, emailIds: Set(refreshed.map(\.id)), &changes)
    }

    /// Applies the effects of all pending and in-flight items that touch `emailIds`, in queue order.
    static func replayQueued(_ db: Database, emailIds: Set<String>, _ changes: inout ChangeSet) throws {
        guard !emailIds.isEmpty else { return }
        for entry in try outboxEntries(db, states: [.pending, .inFlight]) {
            guard let emailId = entry.item.payload.localEmailId, emailIds.contains(emailId) else { continue }
            try applyLocalEffect(db, entry.item.payload, &changes)
        }
    }

    /// The cache-side effect of a mutation. Drafts and sends change no cached email.
    static func applyLocalEffect(_ db: Database, _ payload: OutboxPayload, _ changes: inout ChangeSet) throws {
        switch payload {
        case .setKeywords(let emailId, let add, let remove):
            guard var email = try cachedEmail(db, id: emailId) else { return }
            email.keywords.formUnion(add)
            email.keywords.subtract(remove)
            try upsertEmails(db, [email], &changes)
        case .move(let emailId, let from, let to):
            guard var email = try cachedEmail(db, id: emailId) else { return }
            email.mailboxIds.remove(from)
            email.mailboxIds.insert(to)
            try upsertEmails(db, [email], &changes)
        case .delete(let emailId):
            try deleteEmails(db, ids: [emailId], &changes)
        case .saveDraft, .send:
            break
        }
    }

    static func cachedEmail(_ db: Database, id: String) throws -> EmailSummary? {
        try Row.fetchOne(db, sql: EmailSummary.selectSQL + " WHERE email.id = ?", arguments: [id]).map(EmailSummary.init(row:))
    }
}

extension OutboxPayload {
    /// The cached email whose local state the mutation changes, if any.
    public var localEmailId: String? {
        switch self {
        case .setKeywords(let emailId, _, _), .move(let emailId, _, _), .delete(let emailId): emailId
        case .saveDraft, .send: nil
        }
    }
}
