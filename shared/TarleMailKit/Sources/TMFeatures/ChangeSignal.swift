import Foundation
import Synchronization

/// Tells the feature models that the cache may have changed: after a sync pass, an outbox event or a local action.
/// The store itself has no change notification, so the models re-read when this fires. Signals coalesce.
public final class ChangeSignal: Sendable {
    private let continuations = Mutex<[UUID: AsyncStream<Void>.Continuation]>([:])

    public init() {}

    /// Yields once per burst of changes; ends when the consumer stops iterating.
    public func stream() -> AsyncStream<Void> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuations.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            self?.continuations.withLock { _ = $0.removeValue(forKey: id) }
        }
        return stream
    }

    public func send() {
        let targets = continuations.withLock { Array($0.values) }
        for continuation in targets { continuation.yield() }
    }
}
