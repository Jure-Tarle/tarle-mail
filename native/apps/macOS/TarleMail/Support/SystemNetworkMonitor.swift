import Network
import TMSync

/// Feeds the sync engine with the system's reachability (plans/03 section 7, S6).
struct SystemNetworkMonitor: NetworkMonitor {
    func reachability() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                continuation.yield(path.status == .satisfied)
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "com.tarle.mail.network"))
        }
    }
}
