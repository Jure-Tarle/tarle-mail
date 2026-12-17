import AppKit
import Foundation
import Observation
import TMFeatures
import TMSync

/// An account whose live updates (event source, retries, network listener) can be paused and resumed.
@MainActor
protocol LiveUpdatesTarget: AnyObject {
    func pauseLiveUpdates() async
    func resumeLiveUpdates() async
}

extension AccountSession: LiveUpdatesTarget {
    /// Holds back the event source, the retries and the passes of the sync engine; a running pass finishes first. The
    /// outbox keeps its own queue.
    func pauseLiveUpdates() async {
        await services.engine.pause()
    }

    /// Opens the event source again and runs a pass, which also fetches what changed while paused.
    func resumeLiveUpdates() async {
        guard isRunning else { return }
        await services.engine.resume()
    }
}

/// What the Mac does around the app that matters to live updates.
enum PowerEvent: Equatable, Sendable {
    case willSleep, didWake
}

/// `NSWorkspace.willSleepNotification` and `didWakeNotification` as a stream.
enum SystemPowerEvents {
    static func stream(center: NotificationCenter = NSWorkspace.shared.notificationCenter) -> AsyncStream<PowerEvent> {
        AsyncStream { continuation in
            let observers = [
                center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { _ in
                    continuation.yield(.willSleep)
                },
                center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in
                    continuation.yield(.didWake)
                },
            ]
            nonisolated(unsafe) let tokens = observers
            continuation.onTermination = { _ in tokens.forEach { center.removeObserver($0) } }
        }
    }
}

/// Keeps the live updates of every account running while the app runs, in the foreground and in the background
/// (plans/01 M7.2): the event source of the sync engine reconnects with backoff on its own; this controller stops it
/// while the Mac sleeps or has no network, and starts it again, with a pass, when both are over.
@MainActor
@Observable
final class LiveUpdatesController {
    enum State: Equatable {
        case running
        case pausedForSleep
        case pausedOffline
    }

    private(set) var isSleeping = false
    private(set) var isReachable = true
    /// The last state that was applied to the accounts.
    private(set) var state = State.running

    @ObservationIgnored private let targets: @MainActor () -> [any LiveUpdatesTarget]
    /// Per account: true while it is paused.
    @ObservationIgnored private var paused: [ObjectIdentifier: Bool] = [:]
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    @ObservationIgnored private let holdsActivity: Bool

    /// `holdsActivity` keeps App Nap from throttling the event source while no window is visible; tests turn it off.
    init(targets: @escaping @MainActor () -> [any LiveUpdatesTarget], holdsActivity: Bool = true) {
        self.targets = targets
        self.holdsActivity = holdsActivity
    }

    /// Follows `power` and `reachability` until ``stop()``.
    func start(power: AsyncStream<PowerEvent>, reachability: AsyncStream<Bool>) {
        guard tasks.isEmpty else { return }
        tasks.append(Task { [weak self] in
            for await event in power { await self?.handle(event) }
        })
        tasks.append(Task { [weak self] in
            for await reachable in reachability { await self?.setReachable(reachable) }
        })
        beginActivity()
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        endActivity()
    }

    func handle(_ event: PowerEvent) async {
        isSleeping = event == .willSleep
        await apply()
    }

    func setReachable(_ reachable: Bool) async {
        isReachable = reachable
        await apply()
    }

    /// Puts every account into the state the Mac is in. Also called after an account was added, so it does not start
    /// live while the others are paused. Accounts that already are in the state are left alone.
    func apply() async {
        let wanted: State = isSleeping ? .pausedForSleep : isReachable ? .running : .pausedOffline
        state = wanted
        let current = targets()
        paused = paused.filter { key, _ in current.contains { ObjectIdentifier($0) == key } }
        let shouldPause = wanted != .running
        for target in current {
            let key = ObjectIdentifier(target)
            let before = paused[key]
            guard before != shouldPause else { continue }
            paused[key] = shouldPause
            if shouldPause {
                await target.pauseLiveUpdates()
            } else if before != nil {
                // A new account is already running; only one that was paused starts again.
                await target.resumeLiveUpdates()
            }
        }
        if wanted == .running { beginActivity() } else { endActivity() }
    }

    private func beginActivity() {
        guard holdsActivity, activity == nil, !tasks.isEmpty else { return }
        activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Tarle Mail live updates")
    }

    private func endActivity() {
        guard let activity else { return }
        ProcessInfo.processInfo.endActivity(activity)
        self.activity = nil
    }
}
