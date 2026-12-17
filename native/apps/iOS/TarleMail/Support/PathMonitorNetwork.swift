import Network
import TMSync

/// Reachability from `NWPathMonitor`, one monitor per subscriber.
struct PathMonitorNetwork: NetworkMonitor {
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
