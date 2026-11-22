import Foundation
import Synchronization
import TMStore

/// Tells the feature models that the cache may have changed. With a store, every committed write transaction of the
/// store fires it; ``send()`` adds the triggers the store cannot see: a sync status, an outbox event, a fetched
/// profile or a local action. The models re-read when this fires. Signals coalesce.
public final class ChangeSignal: Sendable {
    /// Every region of the store.
    public static let allRegions: Set<StoreRegion> = [.mailboxes, .emails(), .threads, .outbox, .identities]

    private let store: AccountStore?
    private let continuations = Mutex<[UUID: AsyncStream<Void>.Continuation]>([:])

    /// A signal that only fires on ``send()``.
    public init() {
        store = nil
    }

    /// A signal that also fires when `store` commits a write.
    public init(store: AccountStore) {
        self.store = store
    }

    /// Yields once per burst of changes; ends when the consumer stops iterating.
    public func stream() -> AsyncStream<Void> {
        stream(of: Self.allRegions)
    }

    /// Like ``stream()``, but store writes only count when they touch one of `regions`. ``send()`` always fires.
    public func stream(of regions: Set<StoreRegion>) -> AsyncStream<Void> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuations.withLock { $0[id] = continuation }
        // Subscribed now, not when the consumer starts iterating, so no write in between is missed.
        let storeChanges = store?.changes(of: regions)
        let relay = storeChanges.map { changes in
            Task {
                for await _ in changes { continuation.yield() }
            }
        }
        continuation.onTermination = { [weak self] _ in
            relay?.cancel()
            self?.continuations.withLock { _ = $0.removeValue(forKey: id) }
        }
        return stream
    }

    public func send() {
        let targets = continuations.withLock { Array($0.values) }
        for continuation in targets { continuation.yield() }
    }
}
