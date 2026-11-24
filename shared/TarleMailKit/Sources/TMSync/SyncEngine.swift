import Foundation
import TMJMAP
import TMModel
import TMStore

public struct SyncConfiguration: Sendable, Equatable {
    /// Emails per mailbox page, for the first sync and for ``SyncEngine/loadOlder(mailboxId:)``.
    public var pageSize: Int
    /// `maxChanges` of every `*/changes` call.
    public var maxChanges: Int
    public var backoff: Backoff

    public init(pageSize: Int = 100, maxChanges: Int = 500, backoff: Backoff = Backoff()) {
        self.pageSize = pageSize
        self.maxChanges = maxChanges
        self.backoff = backoff
    }
}

/// Writes server data for some emails into the cache without racing a sync pass. The outbox uses it to roll back.
public protocol CacheReconciler: Sendable {
    /// Fetches `emailIds` and writes the server's version, replaying queued changes on top.
    func reconcile(emailIds: [String]) async throws
}

/// Keeps one account's cache in step with the server (plans/03 section 7, S7).
///
/// Passes run one at a time; a trigger during a pass schedules one more. Each pass reads everything first and then
/// writes data and the new JMAP states in one transaction, so an interrupted pass leaves the previous consistent
/// cache and is simply repeated. Triggers: ``start()``, the event source, ``requestSync()`` (push, manual refresh),
/// network changes and retries with backoff. ``pause()`` holds all of them back until ``resume()``. A 401 stops
/// everything until ``resumeAfterSignIn()``.
public actor SyncEngine: CacheReconciler {
    enum Key {
        static let mailbox = "Mailbox"
        static let email = "Email"
        static let thread = "Thread"

        /// The last email id of the server's list that ``SyncEngine/loadOlder(mailboxId:)`` has reached in a mailbox.
        static func olderBoundary(_ mailboxId: String) -> String { "OlderBoundary:\(mailboxId)" }
    }

    public nonisolated let store: AccountStore
    let service: any MailService
    let configuration: SyncConfiguration
    let network: (any NetworkMonitor)?
    let sleep: @Sendable (Duration) async throws -> Void
    let now: @Sendable () -> Date

    public private(set) var status: SyncStatus = .idle
    private var observers: [UUID: AsyncStream<SyncStatus>.Continuation] = [:]
    private var visibleMailboxId: String?
    private var needsTopPages = false
    private var halted = false
    private var paused = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var dirty = false
    private var waiters: [CheckedContinuation<SyncStatus, Never>] = []
    private var worker: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var failures = 0
    private var listeners: [Task<Void, Never>] = []
    private var locked = false
    private var lockWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        store: AccountStore, service: any MailService, configuration: SyncConfiguration = SyncConfiguration(),
        network: (any NetworkMonitor)? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.service = service
        self.configuration = configuration
        self.network = network
        self.sleep = sleep
        self.now = now
    }

    // MARK: Status

    /// The current status first, then every change. Ends when the consumer stops iterating.
    public func statusUpdates() -> AsyncStream<SyncStatus> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<SyncStatus>.makeStream(bufferingPolicy: .bufferingNewest(16))
        continuation.yield(status)
        observers[id] = continuation
        continuation.onTermination = { _ in Task { await self.removeObserver(id) } }
        return stream
    }

    private func removeObserver(_ id: UUID) {
        observers[id] = nil
    }

    private func setStatus(_ new: SyncStatus) {
        guard new != status else { return }
        status = new
        for observer in observers.values { observer.yield(new) }
    }

    // MARK: Triggers

    /// Listens to the event source and the network monitor and runs the first pass.
    public func start() {
        guard listeners.isEmpty, !halted, !paused else { return }
        let changes = service.stateChanges { [weak self] error in
            guard let self, SyncFailure(error) == .unauthorized else { return }
            Task { await self.halt() }
        }
        listeners.append(Task { [weak self] in
            for await _ in changes {
                await self?.requestSync()
            }
        })
        if let network {
            let reachability = network.reachability()
            listeners.append(Task { [weak self] in
                for await reachable in reachability {
                    await self?.networkChanged(reachable: reachable)
                }
            })
        }
        requestSync()
    }

    /// Stops listening and retrying. A running pass finishes.
    public func stop() {
        for listener in listeners { listener.cancel() }
        listeners = []
        retryTask?.cancel()
        retryTask = nil
    }

    /// Holds back live updates and every scheduled pass (event source, network, retries, ``requestSync()``) and returns
    /// once a running pass has finished. ``sync()`` still runs a pass when asked for explicitly, for a background
    /// refresh. The outbox has its own queue and is not affected. Undone by ``resume()``.
    public func pause() async {
        paused = true
        stop()
        dirty = false
        while worker != nil {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
    }

    /// Ends ``pause()``: connects the event source again and runs one pass, which also fetches what changed meanwhile.
    /// Safe on an engine that was not paused.
    public func resume() {
        paused = false
        start()
    }

    /// Empties the mail cache and loads everything again: pauses, wipes it with ``AccountStore/wipeCache()`` while no
    /// pass or paging call writes, and resumes with a full sync, since no sync state is left. An engine that was
    /// paused before stays paused and syncs fully once it is resumed. The outbox and the account stay as they are.
    public func resetCache() async throws {
        let wasPaused = paused
        await pause()
        await lock()
        defer {
            unlock()
            if !wasPaused { resume() }
        }
        try await store.wipeCache()
    }

    /// Runs a pass soon; several requests while one runs lead to one more pass. For push, event source and refresh.
    public func requestSync() {
        guard !halted, !paused else { return }
        dirty = true
        ensureWorker()
    }

    /// Runs a pass that starts after this call and returns its result, for pull-to-refresh and tests.
    @discardableResult
    public func sync() async -> SyncStatus {
        guard !halted else { return .authFailed }
        return await withCheckedContinuation { continuation in
            waiters.append(continuation)
            dirty = true
            ensureWorker()
        }
    }

    /// The mailbox on screen: its newest page is kept current like the system mailboxes'.
    public func setVisibleMailbox(_ mailboxId: String?) {
        guard mailboxId != visibleMailboxId else { return }
        visibleMailboxId = mailboxId
        needsTopPages = true
        if mailboxId != nil { requestSync() }
    }

    /// Clears `authFailed` after the user signed in again, then syncs. The outbox kept its items.
    public func resumeAfterSignIn() {
        halted = false
        failures = 0
        setStatus(.idle)
        start()
    }

    private func networkChanged(reachable: Bool) {
        guard !halted else { return }
        if reachable {
            requestSync()
        } else if status != .syncing {
            setStatus(.offline)
        }
    }

    private func halt() {
        halted = true
        stop()
        dirty = false
        setStatus(.authFailed)
    }

    private func ensureWorker() {
        guard worker == nil else { return }
        worker = Task { await self.drain() }
    }

    private func drain() async {
        while dirty, !halted {
            dirty = false
            let served = waiters
            waiters = []
            let result = await performPass()
            for waiter in served { waiter.resume(returning: result) }
        }
        let rest = waiters
        waiters = []
        for waiter in rest { waiter.resume(returning: status) }
        worker = nil
        let idle = idleWaiters
        idleWaiters = []
        for waiter in idle { waiter.resume() }
    }

    private func performPass() async -> SyncStatus {
        await lock()
        defer { unlock() }
        setStatus(.syncing)
        do {
            try await runPass()
            failures = 0
            retryTask?.cancel()
            retryTask = nil
            setStatus(.upToDate(now()))
        } catch is CancellationError {
            setStatus(.idle)
        } catch {
            let failure = SyncFailure(error)
            switch failure {
            case .unauthorized:
                halt()
            case .offline:
                setStatus(.offline)
                scheduleRetry(after: nil)
            case .transient(_, let retryAfter):
                setStatus(.error(failure))
                scheduleRetry(after: retryAfter)
            case .forbidden, .rejected:
                setStatus(.error(failure))
            }
        }
        return status
    }

    private func scheduleRetry(after retryAfter: Duration?) {
        failures += 1
        guard !paused else { return }
        let delay = retryAfter ?? configuration.backoff.delay(attempt: failures)
        retryTask?.cancel()
        let sleep = self.sleep
        retryTask = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            await self?.requestSync()
        }
    }

    // MARK: Exclusive cache writes

    private func lock() async {
        guard locked else {
            locked = true
            return
        }
        await withCheckedContinuation { lockWaiters.append($0) }
    }

    /// Hands the lock to the next waiter, which then owns it.
    private func unlock() {
        if lockWaiters.isEmpty {
            locked = false
        } else {
            lockWaiters.removeFirst().resume()
        }
    }

    // MARK: Pass

    private func runPass() async throws {
        let mailboxState = try await store.syncState(for: Key.mailbox)
        let emailState = try await store.syncState(for: Key.email)
        let threadState = try await store.syncState(for: Key.thread)
        let topPages = needsTopPages
        needsTopPages = false
        do {
            if let mailboxState, let emailState, let threadState {
                try await deltaSync(mailbox: mailboxState, email: emailState, thread: threadState, topPages: topPages)
            } else {
                try await fullSync()
            }
        } catch {
            if topPages { needsTopPages = true }
            throw error
        }
    }

    /// First sync, or recovery without usable states: mailboxes, identities, the newest page of every system mailbox
    /// (and the visible one), and a re-check of everything already cached so nothing stale survives.
    private func fullSync() async throws {
        let snapshot = try await service.snapshot()
        var batch = SyncBatch(
            mailboxes: snapshot.mailboxes, replacesAllMailboxes: true, identities: snapshot.identities,
            states: [Key.mailbox: snapshot.mailboxState, Key.email: snapshot.emailState, Key.thread: snapshot.threadState]
        )
        var emails = try await revalidateCachedEmails(into: &batch)
        try await addTopPages(of: snapshot.mailboxes, to: &batch, known: &emails)
        let threadIds = Set(emails.values.map(\.threadId)).union(try await store.allThreadIds())
        try await addThreads(threadIds, to: &batch, known: &emails)
        batch.emails = Array(emails.values)
        try await store.apply(batch)
    }

    private func deltaSync(mailbox: String, email: String, thread: String, topPages: Bool) async throws {
        var mailboxChanges = ChangeAccumulator()
        var emailChanges = ChangeAccumulator()
        var threadChanges = ChangeAccumulator()
        var resync: Set<String> = []
        var states: [String: String] = [:]
        var identities: [Identity]?

        var request = ChangesRequest(
            mailboxSince: mailbox, emailSince: email, threadSince: thread, includeIdentities: true,
            maxChanges: configuration.maxChanges
        )
        // A server that keeps answering hasMoreChanges without progress must not keep the pass running.
        for _ in 0..<1_000 {
            let response = try await service.changes(request)
            if let list = response.identities { identities = list }
            var next = ChangesRequest(maxChanges: configuration.maxChanges)
            next.mailboxSince = try Self.consume(response.mailbox, key: Key.mailbox, into: &mailboxChanges, &resync, &states)
            next.emailSince = try Self.consume(response.email, key: Key.email, into: &emailChanges, &resync, &states)
            next.threadSince = try Self.consume(response.thread, key: Key.thread, into: &threadChanges, &resync, &states)
            guard next.mailboxSince != nil || next.emailSince != nil || next.threadSince != nil else { break }
            request = next
        }

        var batch = SyncBatch(identities: identities, states: states)
        let snapshot = resync.isEmpty ? nil : try await service.snapshot()

        // Mailboxes
        var mailboxes = try await store.mailboxes()
        if let snapshot, resync.contains(Key.mailbox) {
            batch.mailboxes = snapshot.mailboxes
            batch.replacesAllMailboxes = true
            batch.states[Key.mailbox] = snapshot.mailboxState
            mailboxes = snapshot.mailboxes
        } else if !mailboxChanges.isEmpty {
            let fetched = try await service.fetch(FetchRequest(mailboxIds: mailboxChanges.changed.sorted()))
            batch.mailboxes = fetched.mailboxes
            batch.deletedMailboxIds = Array(mailboxChanges.destroyed) + fetched.missingMailboxIds
            let gone = Set(batch.deletedMailboxIds)
            var byId = Dictionary(mailboxes.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
            for mailbox in fetched.mailboxes { byId[mailbox.id] = mailbox }
            mailboxes = byId.values.filter { !gone.contains($0.id) }
        }

        // Emails
        var emails: [String: EmailSummary] = [:]
        var affectedThreads: Set<String> = []
        if let snapshot, resync.contains(Key.email) {
            batch.states[Key.email] = snapshot.emailState
            emails = try await revalidateCachedEmails(into: &batch)
            affectedThreads.formUnion(try await store.allThreadIds())
        } else if !emailChanges.isEmpty {
            let touched = emailChanges.changed.union(emailChanges.destroyed)
            affectedThreads.formUnion(try await store.emails(ids: Array(touched)).map(\.threadId))
            let fetched = try await service.fetch(FetchRequest(emailIds: emailChanges.changed.sorted()))
            for email in fetched.emails { emails[email.id] = email }
            batch.deletedEmailIds = Array(emailChanges.destroyed) + fetched.missingEmailIds
        }
        let emailsChanged = resync.contains(Key.email) || !emailChanges.isEmpty
        if emailsChanged || !mailboxChanges.isEmpty || resync.contains(Key.mailbox) || topPages {
            try await addTopPages(of: mailboxes, to: &batch, known: &emails)
        }

        // Threads
        if let snapshot, resync.contains(Key.thread) {
            batch.states[Key.thread] = snapshot.threadState
            affectedThreads.formUnion(try await store.allThreadIds())
        } else {
            affectedThreads.formUnion(threadChanges.changed)
            batch.deletedThreadIds = Array(threadChanges.destroyed)
        }
        affectedThreads.formUnion(emails.values.map(\.threadId))
        affectedThreads.subtract(batch.deletedThreadIds)
        try await addThreads(affectedThreads, to: &batch, known: &emails)

        batch.emails = Array(emails.values)
        try await store.apply(batch)
    }

    /// Records one `*/changes` answer. Returns the state to continue from when the server has more changes.
    private static func consume(
        _ result: ChangeResult?, key: String, into changes: inout ChangeAccumulator, _ resync: inout Set<String>,
        _ states: inout [String: String]
    ) throws -> String? {
        switch result {
        case nil:
            return nil
        case .cannotCalculateChanges:
            resync.insert(key)
            return nil
        case .changes(let set):
            changes.add(set)
            states[key] = set.newState
            guard set.hasMoreChanges else { return nil }
            guard set.newState != set.oldState else {
                throw SyncFailure.rejected("\(key)/changes reports more changes without a new state")
            }
            return set.newState
        }
    }

    /// Fetches every cached email again. Returns the found ones; the others are marked for removal.
    private func revalidateCachedEmails(into batch: inout SyncBatch) async throws -> [String: EmailSummary] {
        let cached = try await store.allEmailIds()
        guard !cached.isEmpty else { return [:] }
        let fetched = try await service.fetch(FetchRequest(emailIds: cached))
        batch.deletedEmailIds += fetched.missingEmailIds
        return Dictionary(fetched.emails.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
    }

    /// Since `Email/queryChanges` cannot be calculated, the newest page of each tracked mailbox is queried again and
    /// emails missing from the cache are fetched. Tracked are the system mailboxes and the visible one.
    private func addTopPages(
        of mailboxes: [Mailbox], to batch: inout SyncBatch, known emails: inout [String: EmailSummary]
    ) async throws {
        var tracked = mailboxes.filter { $0.role != nil }.map(\.id).sorted()
        if let visibleMailboxId, mailboxes.contains(where: { $0.id == visibleMailboxId }), !tracked.contains(visibleMailboxId) {
            tracked.append(visibleMailboxId)
        }
        guard !tracked.isEmpty else { return }
        let pages = try await service.queryEmailIds(
            tracked.map { EmailListQuery(mailboxId: $0, limit: configuration.pageSize) }
        )
        try await addMissingEmails(Set(pages.flatMap { $0 }), to: &batch, known: &emails)
    }

    /// Fetches those of `ids` that are neither cached nor already in `emails`.
    private func addMissingEmails(
        _ ids: Set<String>, to batch: inout SyncBatch, known emails: inout [String: EmailSummary]
    ) async throws {
        let deleted = Set(batch.deletedEmailIds)
        let candidates = ids.filter { emails[$0] == nil && !deleted.contains($0) }
        let cached = Set(try await store.emails(ids: Array(candidates)).map(\.id))
        let missing = candidates.subtracting(cached).sorted()
        guard !missing.isEmpty else { return }
        let fetched = try await service.fetch(FetchRequest(emailIds: missing))
        for email in fetched.emails { emails[email.id] = email }
    }

    /// Fetches the threads and builds their summaries from all of their emails; emails fetched for that join `emails`.
    private func addThreads(
        _ threadIds: Set<String>, to batch: inout SyncBatch, known emails: inout [String: EmailSummary]
    ) async throws {
        guard !threadIds.isEmpty else { return }
        let fetched = try await service.fetch(FetchRequest(threadIds: threadIds.sorted()))
        batch.deletedThreadIds += fetched.missingThreadIds
        let deleted = Set(batch.deletedEmailIds)
        let wanted = Set(fetched.threads.flatMap(\.emailIds)).filter { emails[$0] == nil && !deleted.contains($0) }
        if !wanted.isEmpty {
            let members = try await service.fetch(FetchRequest(emailIds: wanted.sorted()))
            for email in members.emails { emails[email.id] = email }
        }
        for thread in fetched.threads {
            if let summary = ThreadSummary.make(thread, emails: emails) {
                batch.threads.append(summary)
            } else {
                batch.deletedThreadIds.append(thread.id)
            }
        }
    }

    // MARK: Paging and reconciling

    /// Loads the next older page of `mailboxId` into the cache. Returns how many emails were new; 0 means the mailbox is
    /// complete. The page follows the server's sorted list from where the previous call ended (the last id it saw, kept
    /// as sync state), not from the oldest cached email: a thread sibling cached with the first page is older than
    /// emails the list has not reached yet. Pages that hold nothing new are skipped over.
    @discardableResult
    public func loadOlder(mailboxId: String) async throws -> Int {
        await lock()
        defer { unlock() }
        let key = Key.olderBoundary(mailboxId)
        var boundary = try await store.syncState(for: key)
        var batch = SyncBatch()
        var emails: [String: EmailSummary] = [:]
        while emails.isEmpty {
            let ids: [String]
            do {
                ids = try await service.queryEmailIds([
                    EmailListQuery(mailboxId: mailboxId, anchor: boundary, anchorOffset: 1, limit: configuration.pageSize)
                ]).first ?? []
            } catch let error as JMAPError where error.isAnchorNotFound && boundary != nil {
                // The email the last page ended at left the mailbox: walk the list again from the top.
                boundary = nil
                continue
            }
            guard let last = ids.last else { break }
            boundary = last
            try await addMissingEmails(Set(ids), to: &batch, known: &emails)
        }
        let added = emails.count
        try await addThreads(Set(emails.values.map(\.threadId)), to: &batch, known: &emails)
        batch.emails = Array(emails.values)
        if let boundary { batch.states[key] = boundary }
        try await store.apply(batch)
        return added
    }

    public func reconcile(emailIds: [String]) async throws {
        guard !emailIds.isEmpty else { return }
        await lock()
        defer { unlock() }
        let fetched = try await service.fetch(FetchRequest(emailIds: emailIds))
        try await store.restoreEmails(fetched.emails, missingEmailIds: fetched.missingEmailIds)
    }
}

extension JMAPError {
    var isAnchorNotFound: Bool {
        if case .method(let error) = self, error.type == .anchorNotFound { return true }
        return false
    }
}
