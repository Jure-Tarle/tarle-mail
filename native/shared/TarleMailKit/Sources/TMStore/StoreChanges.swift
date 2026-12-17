import Foundation
import GRDB
import Synchronization

/// A part of the cache a consumer can follow with ``AccountStore/changes(of:)``.
public enum StoreRegion: Hashable, Sendable {
    /// Mailbox records: names, rights, counts.
    case mailboxes
    /// Email headers, keywords and mailbox membership. With a `mailboxId` only changes that touch that mailbox count
    /// (an email that moves counts for both mailboxes); `nil` is every mailbox. Bodies are not part of it.
    case emails(mailboxId: String? = nil)
    case threads
    case outbox
    case identities
}

/// What one committed write transaction changed, as far as the subscriber asked for it.
public struct StoreChange: Equatable, Sendable {
    /// The subscribed regions this transaction touched, as they were subscribed.
    public var regions: Set<StoreRegion>
    /// Mailboxes whose record or whose emails changed, whatever the subscription: the sidebar and the lists use it to
    /// reload only what they show.
    public var mailboxIds: Set<String>

    public init(regions: Set<StoreRegion>, mailboxIds: Set<String>) {
        self.regions = regions
        self.mailboxIds = mailboxIds
    }
}

/// Collects what a write transaction touches. Write helpers fill it in; ``AccountStore`` publishes it once the
/// transaction has committed.
struct ChangeSet: Sendable {
    private(set) var mailboxes = false
    private(set) var emails = false
    private(set) var threads = false
    private(set) var outbox = false
    private(set) var identities = false
    private var recordMailboxIds: Set<String> = []
    private var emailMailboxIds: Set<String> = []

    var isEmpty: Bool { !(mailboxes || emails || threads || outbox || identities) }

    mutating func mailboxRecordsChanged<S: Sequence<String>>(_ ids: S) {
        mailboxes = true
        recordMailboxIds.formUnion(ids)
    }

    /// `mailboxIds` are the mailboxes the emails were in before and are in after the change.
    mutating func emailsChanged<S: Sequence<String>>(in mailboxIds: S) {
        emails = true
        emailMailboxIds.formUnion(mailboxIds)
    }

    mutating func threadsChanged() { threads = true }
    mutating func outboxChanged() { outbox = true }
    mutating func identitiesChanged() { identities = true }

    func change(for subscription: Set<StoreRegion>) -> StoreChange? {
        let touched = subscription.filter { region in
            switch region {
            case .mailboxes: mailboxes
            case .emails(let mailboxId): emails && (mailboxId.map(emailMailboxIds.contains) ?? true)
            case .threads: threads
            case .outbox: outbox
            case .identities: identities
            }
        }
        guard !touched.isEmpty else { return nil }
        return StoreChange(regions: touched, mailboxIds: recordMailboxIds.union(emailMailboxIds))
    }
}

/// The subscribers of one store. Yields never block; a stream ends when its consumer stops.
final class StoreChangeHub: Sendable {
    private struct Subscription {
        var regions: Set<StoreRegion>
        var continuation: AsyncStream<StoreChange>.Continuation
    }

    private let subscriptions = Mutex<[UUID: Subscription]>([:])

    func stream(of regions: Set<StoreRegion>) -> AsyncStream<StoreChange> {
        let id = UUID()
        // Unbounded: dropping a change would lose its mailbox ids. Consumers only ever re-read, so they keep up.
        let (stream, continuation) = AsyncStream<StoreChange>.makeStream(bufferingPolicy: .unbounded)
        subscriptions.withLock { $0[id] = Subscription(regions: regions, continuation: continuation) }
        continuation.onTermination = { [weak self] _ in
            self?.subscriptions.withLock { _ = $0.removeValue(forKey: id) }
        }
        return stream
    }

    func publish(_ changes: ChangeSet) {
        let targets = subscriptions.withLock { Array($0.values) }
        for target in targets {
            if let change = changes.change(for: target.regions) { target.continuation.yield(change) }
        }
    }

    var subscriptionCount: Int { subscriptions.withLock { $0.count } }

    func finish() {
        let targets = subscriptions.withLock { subscriptions in
            defer { subscriptions = [:] }
            return Array(subscriptions.values)
        }
        for target in targets { target.continuation.finish() }
    }
}

extension AccountStore {
    /// Emits once for every committed write transaction that touched one of `regions`: the apply of a sync batch, an
    /// optimistic change, an outbox update or a prune each count as one, however many rows they wrote. Reads, rolled
    /// back transactions and writes that only store sync states emit nothing. The subscription starts when this is
    /// called; the stream ends when the consumer stops iterating or the store is destroyed.
    public func changes(of regions: Set<StoreRegion>) -> AsyncStream<StoreChange> {
        changeHub.stream(of: regions)
    }

    /// Runs `updates` in one write transaction; after it committed, subscribers hear what it changed.
    func write<T: Sendable>(_ updates: @Sendable (Database, inout ChangeSet) throws -> T) async throws -> T {
        let hub = changeHub
        return try await database.write { db in
            var changes = ChangeSet()
            let result = try updates(db, &changes)
            if !changes.isEmpty {
                let committed = changes
                db.afterNextTransaction { _ in hub.publish(committed) }
            }
            return result
        }
    }
}
