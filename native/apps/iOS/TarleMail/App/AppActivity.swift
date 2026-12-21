import BackgroundTasks
import Foundation
import SwiftUI
import Synchronization
import TMFeatures
import TMModel
import UIKit

/// Which scenes are in the foreground. The app is "in the foreground" while at least one scene is, so a second iPad
/// window keeps the live connection when the first one goes away.
struct ForegroundTracker: Equatable {
    enum Change: Equatable {
        case foreground, background
    }

    private var scenes: Set<UUID> = []

    var isForeground: Bool { !scenes.isEmpty }

    /// Returns the change of the app as a whole, nil when the scene's phase did not change it. `.inactive` still counts
    /// as foreground: the app switcher and the Control Center pass through it.
    mutating func update(scene: UUID, phase: ScenePhase) -> Change? {
        let was = isForeground
        if phase == .background { scenes.remove(scene) } else { scenes.insert(scene) }
        guard was != isForeground else { return nil }
        return isForeground ? .foreground : .background
    }
}

/// What the app does around its life cycle (plans/02 I7.2, I7.4): live updates only in the foreground, a refresh task and
/// a short sync for a silent push in the background, the work after each sync (local notifications, badge), and the
/// storage limits in the background.
@MainActor
final class AppActivity {
    /// `<bundle id>.refresh`, also listed in the Info.plist's `BGTaskSchedulerPermittedIdentifiers`.
    nonisolated static var refreshIdentifier: String { (Bundle.main.bundleIdentifier ?? "com.tarle.mail.ios") + ".refresh" }
    /// The system decides when the refresh runs; this is the earliest it may.
    static let refreshInterval: TimeInterval = 15 * 60

    private(set) var tracker = ForegroundTracker()
    var isForeground: Bool { tracker.isForeground }

    private let environment: AppEnvironment
    private let notifier: NewMailNotifier
    private let storage: StorageManager
    private let notifications: NotificationPreferences
    private let prefetcher: AttachmentPrefetcher?
    /// Opens the accounts (set by the container); a background launch has none open yet.
    var start: @MainActor () async -> Void = {}
    private var observers: [AccountID: Task<Void, Never>] = [:]

    init(
        environment: AppEnvironment, notifier: NewMailNotifier, storage: StorageManager, notifications: NotificationPreferences,
        prefetcher: AttachmentPrefetcher? = nil
    ) {
        self.environment = environment
        self.notifier = notifier
        self.storage = storage
        self.notifications = notifications
        self.prefetcher = prefetcher
    }

    // MARK: Foreground and background

    /// Called by every scene on a change of its phase.
    func scenePhaseChanged(scene: UUID, phase: ScenePhase) async {
        switch tracker.update(scene: scene, phase: phase) {
        case .foreground: await resumeLiveUpdates()
        case .background: await suspendLiveUpdates()
        case nil: break
        }
    }

    /// The event source and the retries stop, and a refresh task is asked for. The outbox keeps going: it needs the
    /// network only while it has something to send.
    func suspendLiveUpdates() async {
        scheduleRefresh()
        let work = BackgroundWork("tm.suspend")
        defer { work.end() }
        // The user may come back while this waits; an account paused after that would stay without updates.
        for session in environment.sessions where !isForeground { await session.services.engine.pause() }
        await notifier.updateBadge()
        for session in environment.sessions where !isForeground { await storage.enforce(session) }
    }

    /// Connects again and syncs. Safe on an engine that was never paused.
    func resumeLiveUpdates() async {
        await notifications.refreshAuthorization()
        for session in environment.sessions { await session.services.engine.resume() }
        await notifier.updateBadge()
    }

    // MARK: After a sync

    /// Follows the sync of every session: a pass that ended up to date may announce mail, set the badge and, in the
    /// background, apply the storage limits. Call it again when the sessions change.
    func observe(_ sessions: [AccountSession]) {
        let ids = Set(sessions.map(\.id))
        for (id, task) in observers where !ids.contains(id) {
            task.cancel()
            observers[id] = nil
        }
        for session in sessions where observers[session.id] == nil {
            observers[session.id] = Task { [weak self] in
                let updates = await session.services.engine.statusUpdates()
                for await status in updates {
                    guard case .upToDate = status else { continue }
                    await self?.synced(session)
                }
            }
        }
    }

    private func synced(_ session: AccountSession) async {
        await notifier.sessionSynced(session)
        await notifier.updateBadge()
        // Never while the app is in use: the limits would drop the older mail the user has just scrolled to.
        if !isForeground { await storage.enforce(session) }
        await prefetcher?.prefetch(session)
    }

    // MARK: Background work

    /// Asks the system for a refresh later (plans/02 I7.4). No promise of when, or whether, it runs.
    func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: Self.refreshInterval)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// One delta sync and one outbox pass per account, then what follows a sync. Returns false when a sync did not end
    /// up to date. When the app is not in the foreground the live connection is closed again afterwards.
    @discardableResult
    func runBackgroundSync() async -> Bool {
        await start()
        var succeeded = true
        for session in environment.sessions {
            let status = await session.services.engine.sync()
            await session.services.outbox.process()
            if case .upToDate = status {
                await synced(session)
            } else {
                succeeded = false
            }
        }
        for session in environment.sessions where !isForeground { await session.services.engine.pause() }
        return succeeded
    }

    /// A push with `content-available` starts a short sync (plans/02 I7.4). The system gives such a wake about 30 seconds.
    func handleSilentPush(limit: Duration = .seconds(20)) async -> UIBackgroundFetchResult {
        // A race, not a task group: a group would wait for the sync even after the time is up.
        let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<Bool?, Never>) in
            let once = ResumeOnce(continuation)
            Task { @MainActor in once.resume(await self.runBackgroundSync()) }
            Task {
                try? await Task.sleep(for: limit)
                once.resume(nil)
            }
        }
        switch outcome {
        case true?: return .newData
        case false?: return .failed
        case nil: return .noData
        }
    }

    /// Runs when the system starts the refresh task. It always asks for the next one first.
    func handle(refresh task: BGAppRefreshTask) {
        scheduleRefresh()
        let once = CompletionOnce(task)
        let work = Task { @MainActor in
            let success = await runBackgroundSync()
            once.complete(success: success)
        }
        task.expirationHandler = {
            work.cancel()
            once.complete(success: false)
        }
    }
}

/// `setTaskCompleted` may be called once; the work and the expiration both want to.
private final class CompletionOnce: Sendable {
    nonisolated(unsafe) private let task: BGTask
    private let done = Mutex(false)

    init(_ task: BGTask) {
        self.task = task
    }

    func complete(success: Bool) {
        let first = done.withLock { done in
            defer { done = true }
            return !done
        }
        if first { task.setTaskCompleted(success: success) }
    }
}

/// Resumes a continuation with the first answer; later ones are ignored.
private final class ResumeOnce: Sendable {
    private let continuation: Mutex<CheckedContinuation<Bool?, Never>?>

    init(_ continuation: CheckedContinuation<Bool?, Never>) {
        self.continuation = Mutex(continuation)
    }

    func resume(_ value: Bool?) {
        continuation.withLock { stored in
            stored?.resume(returning: value)
            stored = nil
        }
    }
}
