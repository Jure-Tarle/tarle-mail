import Foundation
import Observation
import TMFeatures
import TMModel

/// What keeps running while the app has no window to show it: live updates that follow sleep and network, local
/// notifications and the Dock badge, and the cache limits (plans/01 M7). It follows the accounts of the app.
/// Built for the real app only; the tests and the UI-test environment run without it.
@MainActor
final class BackgroundServices {
    let liveUpdates: LiveUpdatesController
    let notifier: MailNotifier
    let center: SystemNotificationCenter

    private let environment: AppEnvironment
    private let retention: RetentionEnforcer
    private var followTask: Task<Void, Never>?
    private var retentionTasks: [AccountID: Task<Void, Never>] = [:]
    private var didAskForNotifications = false

    init(app: AppModel) {
        let environment = app.environment
        self.environment = environment
        retention = app.retention
        center = SystemNotificationCenter()
        notifier = MailNotifier(center: center)
        liveUpdates = LiveUpdatesController(targets: { environment.sessions })
        center.handler = NotificationActionHandler(
            session: { environment.session(for: $0) }, snapshots: app.snapshots,
            open: { [weak app] account, email in app?.open(emailID: email, account: account) },
            report: { [center] content in await center.post(content) })
    }

    func start() {
        guard followTask == nil else { return }
        liveUpdates.start(power: SystemPowerEvents.stream(), reachability: SystemNetworkMonitor().reachability())
        let environment = environment
        // The accounts open after the restore and change with every sign-in and sign-out.
        let accounts = Observations { environment.sessions.map { "\($0.id.rawValue):\($0.isRunning)" } }
        followTask = Task { [weak self] in
            for await _ in accounts { await self?.accountsChanged() }
        }
    }

    func stop() {
        followTask?.cancel()
        followTask = nil
        retentionTasks.values.forEach { $0.cancel() }
        retentionTasks = [:]
        liveUpdates.stop()
        notifier.stop()
    }

    private func accountsChanged() async {
        let sessions = environment.sessions
        if !sessions.isEmpty, !didAskForNotifications {
            didAskForNotifications = true
            _ = await center.requestAuthorization()
        }
        await liveUpdates.apply()
        notifier.reconcile(sessions)
        let ids = Set(sessions.map(\.id))
        for id in retentionTasks.keys where !ids.contains(id) {
            retentionTasks[id]?.cancel()
            retentionTasks[id] = nil
            retention.forget(id)
        }
        for session in sessions where retentionTasks[session.id] == nil {
            let changes = session.changes(of: [.emails()])
            retentionTasks[session.id] = Task { [weak self] in
                for await _ in changes { await self?.retention.enforceIfDue(session) }
            }
        }
    }
}
