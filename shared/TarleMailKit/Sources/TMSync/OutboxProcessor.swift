import Foundation
import TMJMAP
import TMModel
import TMStore

public struct OutboxConfiguration: Sendable, Equatable {
    /// Local undo-send delay before a send goes out; clamped to ``undoDelayRange``.
    public var undoDelay: Duration
    public var backoff: Backoff

    public static let undoDelayRange: ClosedRange<Duration> = .zero ... .seconds(30)

    public init(undoDelay: Duration = .seconds(10), backoff: Backoff = Backoff()) {
        self.undoDelay = undoDelay
        self.backoff = backoff
    }
}

/// The signed-in user's permission on a Tarle Mail mailbox, for example from `GET /api/v1/me` (TMServerAPI).
public protocol MailboxPermissionProvider: Sendable {
    /// Nil when unknown; the JMAP mailbox rights decide then.
    func permission(forMailbox mailboxId: String) async -> MailboxPermission?
}

public enum OutboxError: Error, Equatable, Sendable {
    /// The draft has no sender identity, or the identity is not (or no longer) available.
    case unknownIdentity
    /// The identity's mailbox does not allow sending (`read_only`).
    case notPermitted(mailboxId: String)
}

/// A rejected item. Its optimistic change has been rolled back for `emailIds`.
public struct OutboxFailure: Sendable, Equatable {
    public var id: UUID
    public var kind: OutboxKind
    public var emailIds: [String]
    public var reason: String
    /// The server or the local rights check refused the action (403, `forbidden`, `read_only`).
    public var isForbidden: Bool
}

public enum OutboxEvent: Sendable, Equatable {
    case completed(id: UUID, kind: OutboxKind)
    case draftSaved(id: UUID, draftId: UUID, emailId: String)
    /// `submissionId` is nil when a retry found the message already sent.
    case sent(id: UUID, draftId: UUID, submissionId: String?)
    case failed(OutboxFailure)
    /// A 401 stopped processing; the items stay queued until ``OutboxProcessor/resumeAfterSignIn()``.
    case authFailed
}

/// Sends queued mutations in order (plans/03 section 5, rules 1 to 3; section 7, S8).
///
/// Mutations are applied to the cache when queued and rolled back from the server's version when rejected. Transient
/// errors keep the item queued and retry with backoff; the queue order is kept by stopping at the first such item.
/// A send waits out its undo delay first (``OutboxPayload/send(_:sendAfter:)`` persists the moment), then goes in two
/// steps whose progress is persisted: create the draft, then submit it. After an uncertain outcome the processor
/// checks the server before repeating a step, so a lost response never sends twice.
public actor OutboxProcessor {
    public nonisolated let store: AccountStore
    let service: any MailService
    let reconciler: any CacheReconciler
    let configuration: OutboxConfiguration
    let permissions: (any MailboxPermissionProvider)?
    let network: (any NetworkMonitor)?
    let sleep: @Sendable (Duration) async throws -> Void
    let now: @Sendable () -> Date

    private var observers: [UUID: AsyncStream<OutboxEvent>.Continuation] = [:]
    private var halted = false
    private var dirty = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var worker: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?
    private var wakeAt: Date?
    private var listener: Task<Void, Never>?
    private var started = false

    public init(
        store: AccountStore, service: any MailService, reconciler: any CacheReconciler,
        configuration: OutboxConfiguration = OutboxConfiguration(), permissions: (any MailboxPermissionProvider)? = nil,
        network: (any NetworkMonitor)? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.service = service
        self.reconciler = reconciler
        self.configuration = configuration
        self.permissions = permissions
        self.network = network
        self.sleep = sleep
        self.now = now
    }

    // MARK: Events

    public func events() -> AsyncStream<OutboxEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<OutboxEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
        observers[id] = continuation
        continuation.onTermination = { _ in Task { await self.removeObserver(id) } }
        return stream
    }

    private func removeObserver(_ id: UUID) {
        observers[id] = nil
    }

    private func emit(_ event: OutboxEvent) {
        for observer in observers.values { observer.yield(event) }
    }

    // MARK: Queueing

    @discardableResult
    public func setKeywords(emailId: String, add: Set<Keyword> = [], remove: Set<Keyword> = []) async throws -> UUID {
        try await enqueue(.setKeywords(emailId: emailId, add: add, remove: remove))
    }

    @discardableResult
    public func move(emailId: String, from: String, to: String) async throws -> UUID {
        try await enqueue(.move(emailId: emailId, from: from, to: to))
    }

    /// Like the server: mail outside Trash and Drafts moves to the Trash of its mailbox; there it is destroyed.
    @discardableResult
    public func delete(emailId: String) async throws -> UUID {
        if let email = try await store.email(id: emailId) {
            let refs = email.mailboxIds.compactMap(MailboxRef.init(encoded:))
            let permanent = refs.contains { ref in
                if case .role(_, let role) = ref { return role == .trash || role == .drafts }
                return false
            }
            if !permanent, let current = email.mailboxIds.sorted().first, let ref = MailboxRef(encoded: current) {
                return try await enqueue(
                    .move(emailId: emailId, from: current, to: MailboxRef.role(mailboxId: ref.ownerMailboxId, role: .trash).encoded)
                )
            }
        }
        return try await enqueue(.delete(emailId: emailId))
    }

    @discardableResult
    public func saveDraft(_ draft: Draft) async throws -> UUID {
        try await enqueue(.saveDraft(draft))
    }

    /// Queues a send after checking locally that the identity may send. `undoDelay` defaults to the configured one;
    /// both are clamped to 0–30 s. Until the delay is over, ``cancelSend(id:)`` takes it back.
    @discardableResult
    public func send(_ draft: Draft, undoDelay: Duration? = nil) async throws -> UUID {
        _ = try await sendingIdentity(for: draft)
        let delay = min(max(undoDelay ?? configuration.undoDelay, OutboxConfiguration.undoDelayRange.lowerBound),
                        OutboxConfiguration.undoDelayRange.upperBound)
        let sendAfter = now().addingTimeInterval(delay.timeInterval)
        return try await enqueue(.send(draft, sendAfter: sendAfter))
    }

    /// Takes a send back while it waits for its delay, also after a restart. Returns the draft to reopen, or nil when
    /// the send has already started.
    public func cancelSend(id: UUID) async throws -> Draft? {
        guard let entry = try await store.outbox(states: [.pending]).first(where: { $0.id == id }),
              case .send = entry.item.payload,
              let item = try await store.cancelPendingOutbox(id: id),
              case .send(let draft, _) = item.payload
        else { return nil }
        return draft
    }

    /// Takes a draft save back while it waits in the queue, so a discarded composer leaves no server draft. Returns
    /// false when it is not a waiting draft save (it already started or finished).
    public func cancelPendingSave(id: UUID) async throws -> Bool {
        guard let entry = try await store.outbox(states: [.pending]).first(where: { $0.id == id }),
              case .saveDraft = entry.item.payload
        else { return false }
        return try await store.cancelPendingOutbox(id: id) != nil
    }

    /// Queues a failed item again.
    public func retry(id: UUID) async throws {
        try await store.requeueOutbox(id: id, lastError: nil)
        requestProcessing()
    }

    /// Drops a failed item for good.
    public func discard(id: UUID) async throws {
        guard try await store.outbox(states: [.failed]).contains(where: { $0.id == id }) else { return }
        try await store.deleteOutbox(id: id)
    }

    private func enqueue(_ payload: OutboxPayload) async throws -> UUID {
        let item = OutboxItem(payload: payload, createdAt: now())
        try await store.enqueueApplyingLocally(item)
        requestProcessing()
        return item.id
    }

    // MARK: Running

    /// After a launch: items that were in flight when the app ended become pending again (their progress decides how
    /// they continue), then processing starts and follows the network.
    public func start() async throws {
        guard !started else { return }
        started = true
        try await store.resetInFlightOutbox()
        if let network {
            let reachability = network.reachability()
            listener = Task { [weak self] in
                for await reachable in reachability where reachable {
                    await self?.requestProcessing()
                }
            }
        }
        requestProcessing()
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        retryTask?.cancel()
        retryTask = nil
        wakeTask?.cancel()
        wakeTask = nil
        wakeAt = nil
        started = false
    }

    public func resumeAfterSignIn() {
        halted = false
        requestProcessing()
    }

    public func requestProcessing() {
        guard !halted else { return }
        dirty = true
        ensureWorker()
    }

    /// Runs one pass that starts after this call and waits for it.
    public func process() async {
        guard !halted else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
            dirty = true
            ensureWorker()
        }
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
            await runPass()
            for waiter in served { waiter.resume() }
        }
        let rest = waiters
        waiters = []
        for waiter in rest { waiter.resume() }
        worker = nil
    }

    private func runPass() async {
        let entries: [OutboxEntry]
        do {
            try await finishRollbacks()
            entries = try await store.outbox(states: [.pending])
        } catch {
            scheduleRetry(attempt: 1, after: nil)
            return
        }
        var nextDue: Date?
        for entry in entries {
            if case .send(_, let sendAfter) = entry.item.payload, sendAfter > now() {
                nextDue = min(nextDue ?? sendAfter, sendAfter)
                continue
            }
            let claimed: OutboxEntry?
            do {
                claimed = try await store.claimOutbox(id: entry.id)
            } catch {
                scheduleRetry(attempt: 1, after: nil)
                return
            }
            guard let claimed else { continue }
            guard await handle(claimed) else { return }
        }
        scheduleWake(at: nextDue)
    }

    /// Returns false when processing has to pause (transient error or 401).
    private func handle(_ entry: OutboxEntry) async -> Bool {
        let result: Outcome
        do {
            result = try await perform(entry)
        } catch {
            result = Self.outcome(for: error)
        }
        do {
            switch result {
            case .done(let event):
                try await store.deleteOutbox(id: entry.id)
                retryTask?.cancel()
                retryTask = nil
                emit(event)
                if case .send(let draft, _) = entry.item.payload, let saved = draft.emailId {
                    // The send replaces the draft the user had saved before; losing that cleanup is harmless.
                    _ = try? await service.destroy(emailId: saved)
                }
                return true
            case .failed(let reason, let isForbidden):
                try await fail(entry, reason: reason, isForbidden: isForbidden)
                return true
            case .retry(let reason, let retryAfter):
                try await store.requeueOutbox(id: entry.id, lastError: reason)
                scheduleRetry(attempt: entry.item.attempts, after: retryAfter)
                return false
            case .unauthorized:
                try await store.requeueOutbox(id: entry.id, lastError: "unauthorized")
                halted = true
                retryTask?.cancel()
                retryTask = nil
                emit(.authFailed)
                return false
            }
        } catch {
            // The store failed; the item stays as it is and the next pass tries again.
            scheduleRetry(attempt: entry.item.attempts, after: nil)
            return false
        }
    }

    enum Outcome {
        case done(OutboxEvent)
        case failed(reason: String, isForbidden: Bool)
        case retry(reason: String, retryAfter: Duration?)
        case unauthorized
    }

    static func outcome(for error: any Error) -> Outcome {
        if let error = error as? OutboxError {
            switch error {
            case .unknownIdentity: return .failed(reason: "unknownIdentity", isForbidden: false)
            case .notPermitted: return .failed(reason: "forbidden: mailbox does not allow sending", isForbidden: true)
            }
        }
        switch SyncFailure(error) {
        case .unauthorized: return .unauthorized
        case .offline: return .retry(reason: "offline", retryAfter: nil)
        case .transient(let reason, let retryAfter): return .retry(reason: reason, retryAfter: retryAfter)
        case .forbidden: return .failed(reason: "forbidden", isForbidden: true)
        case .rejected(let reason): return .failed(reason: reason, isForbidden: false)
        }
    }

    private static func rejected(_ rejection: SetRejection) -> Outcome {
        let reason = rejection.description.map { "\(rejection.type): \($0)" } ?? rejection.type
        return .failed(reason: reason, isForbidden: rejection.type == "forbidden")
    }

    private func scheduleRetry(attempt: Int, after retryAfter: Duration?) {
        let delay = retryAfter ?? configuration.backoff.delay(attempt: max(attempt, 1))
        retryTask?.cancel()
        let sleep = self.sleep
        retryTask = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            await self?.requestProcessing()
        }
    }

    /// Wakes the processor when the next undo delay ends.
    private func scheduleWake(at date: Date?) {
        guard let date, date != wakeAt else { return }
        wakeTask?.cancel()
        wakeAt = date
        let delay = Duration.milliseconds(Int64(max(0, date.timeIntervalSince(now())) * 1000))
        let sleep = self.sleep
        wakeTask = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            await self?.woke()
        }
    }

    private func woke() {
        wakeAt = nil
        requestProcessing()
    }

    // MARK: Rollback

    private func fail(_ entry: OutboxEntry, reason: String, isForbidden: Bool) async throws {
        var progress = Progress(entry.progress)
        let emailIds = entry.item.payload.localEmailId.map { [$0] } ?? []
        progress.rollbackPending = !emailIds.isEmpty
        try await store.failOutbox(
            id: entry.id, lastError: reason, progress: progress.encoded, refreshed: [], missingEmailIds: []
        )
        try? await rollBack(entry.id, emailIds: emailIds, progress: progress)
        emit(.failed(OutboxFailure(id: entry.id, kind: entry.item.kind, emailIds: emailIds, reason: reason, isForbidden: isForbidden)))
    }

    /// Restores the server's version of the emails a failed item changed. Retried each pass until it worked.
    private func rollBack(_ id: UUID, emailIds: [String], progress: Progress) async throws {
        guard progress.rollbackPending else { return }
        try await reconciler.reconcile(emailIds: emailIds)
        var done = progress
        done.rollbackPending = false
        try await store.setOutboxProgress(done.encoded, id: id)
    }

    /// A rollback that fails again (for example offline) waits for the next pass and blocks nothing.
    private func finishRollbacks() async throws {
        for entry in try await store.outbox(states: [.failed]) {
            let progress = Progress(entry.progress)
            guard progress.rollbackPending else { continue }
            try? await rollBack(entry.id, emailIds: entry.item.payload.localEmailId.map { [$0] } ?? [], progress: progress)
        }
    }

    // MARK: Performing

    private func perform(_ entry: OutboxEntry) async throws -> Outcome {
        switch entry.item.payload {
        case .setKeywords(let emailId, let add, let remove):
            return try await result(of: service.update(emailId: emailId, .keywords(add: add, remove: remove)), entry)
        case .move(let emailId, _, let to):
            return try await result(of: service.update(emailId: emailId, .move(to: to)), entry)
        case .delete(let emailId):
            switch try await service.destroy(emailId: emailId) {
            case .done: return .done(.completed(id: entry.id, kind: entry.item.kind))
            // Already gone is what a delete wants.
            case .rejected(let rejection) where rejection.isNotFound: return .done(.completed(id: entry.id, kind: entry.item.kind))
            case .rejected(let rejection): return Self.rejected(rejection)
            }
        case .saveDraft(let draft):
            return try await saveDraft(draft, entry)
        case .send(let draft, _):
            return try await send(draft, entry)
        }
    }

    private func result(of outcome: SetOutcome, _ entry: OutboxEntry) -> Outcome {
        switch outcome {
        case .done: .done(.completed(id: entry.id, kind: entry.item.kind))
        case .rejected(let rejection): Self.rejected(rejection)
        }
    }

    private func saveDraft(_ draft: Draft, _ entry: OutboxEntry) async throws -> Outcome {
        let identity = try await draftIdentity(for: draft)
        var progress = Progress(entry.progress)
        if progress.draftAttempted, let found = try await findDraft(messageId: draft.messageId) {
            return try await draftSaved(draft, emailId: found, entry)
        }
        progress.draftAttempted = true
        try await store.setOutboxProgress(progress.encoded, id: entry.id)
        switch try await service.createDraft(
            Self.emailDraft(draft, identity: identity), messageId: draft.messageId, destroying: draft.emailId.map { [$0] } ?? []
        ) {
        case .created(let emailId): return try await draftSaved(draft, emailId: emailId, entry)
        case .rejected(let rejection): return Self.rejected(rejection)
        }
    }

    /// Later queued saves and sends of the same draft replace this server copy, not the one before.
    private func draftSaved(_ draft: Draft, emailId: String, _ entry: OutboxEntry) async throws -> Outcome {
        for later in try await store.outbox(states: [.pending]) {
            switch later.item.payload {
            case .saveDraft(var other) where other.id == draft.id:
                other.emailId = emailId
                try await store.updatePendingOutboxPayload(.saveDraft(other), id: later.id)
            case .send(var other, let sendAfter) where other.id == draft.id:
                other.emailId = emailId
                try await store.updatePendingOutboxPayload(.send(other, sendAfter: sendAfter), id: later.id)
            default:
                break
            }
        }
        return .done(.draftSaved(id: entry.id, draftId: draft.id, emailId: emailId))
    }

    private func findDraft(messageId: String) async throws -> String? {
        try await service.lookupSend(messageId: messageId, draftEmailId: nil).messages.first(where: Self.isDraft)?.id
    }

    private func send(_ draft: Draft, _ entry: OutboxEntry) async throws -> Outcome {
        let identity = try await sendingIdentity(for: draft)
        var progress = Progress(entry.progress)
        let sent = Outcome.done(.sent(id: entry.id, draftId: draft.id, submissionId: nil))

        // Step 1: the draft to submit, created once.
        if progress.draftEmailId == nil {
            if progress.draftAttempted {
                let lookup = try await service.lookupSend(messageId: draft.messageId, draftEmailId: nil)
                if lookup.messages.contains(where: { !Self.isDraft($0) }) { return sent }
                progress.draftEmailId = lookup.messages.first(where: Self.isDraft)?.id
            }
            if progress.draftEmailId == nil {
                progress.draftAttempted = true
                try await store.setOutboxProgress(progress.encoded, id: entry.id)
                switch try await service.createDraft(
                    Self.emailDraft(draft, identity: identity), messageId: draft.messageId, destroying: []
                ) {
                case .created(let emailId): progress.draftEmailId = emailId
                case .rejected(let rejection): return Self.rejected(rejection)
                }
            }
            try await store.setOutboxProgress(progress.encoded, id: entry.id)
        }
        guard let draftEmailId = progress.draftEmailId else { return .failed(reason: "no draft", isForbidden: false) }

        // Step 2: submit. The server deletes the draft when it sends, so a vanished draft means it went out.
        if progress.submissionAttempted {
            let lookup = try await service.lookupSend(messageId: draft.messageId, draftEmailId: draftEmailId)
            if lookup.draftExists == false || lookup.submittedEmailIds.contains(draftEmailId)
                || lookup.messages.contains(where: { !Self.isDraft($0) }) {
                return sent
            }
        }
        progress.submissionAttempted = true
        try await store.setOutboxProgress(progress.encoded, id: entry.id)
        switch try await service.submit(identityId: identity.id, emailId: draftEmailId) {
        case .created(let submissionId):
            return .done(.sent(id: entry.id, draftId: draft.id, submissionId: submissionId))
        case .rejected(let rejection):
            return Self.rejected(rejection)
        }
    }

    // MARK: Identities and rights

    private func draftIdentity(for draft: Draft) async throws -> Identity {
        guard let identityId = draft.identityId,
              let identity = try await store.identities().first(where: { $0.id == identityId })
        else { throw OutboxError.unknownIdentity }
        return identity
    }

    /// The identity, if its mailbox allows sending: the server's permission when known, else `maySubmit` of the
    /// cached JMAP mailbox. Unknown rights refuse.
    private func sendingIdentity(for draft: Draft) async throws -> Identity {
        let identity = try await draftIdentity(for: draft)
        let mailboxId = identity.id.mailboxId
        let allowed: Bool
        if let permission = await permissions?.permission(forMailbox: mailboxId) {
            allowed = permission.canSend
        } else {
            allowed = try await store.mailboxes().first(where: { $0.id == mailboxId })?.myRights.maySubmit ?? false
        }
        guard allowed else { throw OutboxError.notPermitted(mailboxId: mailboxId) }
        return identity
    }

    static func emailDraft(_ draft: Draft, identity: Identity) -> EmailDraft {
        EmailDraft(
            mailbox: .role(mailboxId: identity.id.mailboxId, role: .drafts),
            from: EmailAddress(name: identity.name.isEmpty ? nil : identity.name, email: identity.email),
            to: draft.to, cc: draft.cc, bcc: draft.bcc, subject: draft.subject, textBody: draft.textBody,
            htmlBody: draft.htmlBody, inReplyTo: draft.inReplyTo, references: draft.references,
            attachments: draft.attachments.map {
                EmailDraft.Attachment(
                    blobId: $0.blobId, name: $0.name ?? "attachment", type: $0.type, cid: $0.cid, isInline: $0.isInline
                )
            }
        )
    }

    static func isDraft(_ email: EmailSummary) -> Bool {
        email.keywords.contains(.draft) || email.mailboxIds.contains { id in
            if case .role(_, .drafts) = MailboxRef(encoded: id) { return true }
            return false
        }
    }
}

/// What the processor keeps per item between attempts, stored as JSON in ``OutboxEntry/progress``.
struct Progress: Codable, Equatable {
    /// A draft create was sent; its outcome may be unknown.
    var draftAttempted = false
    /// The server draft a send submits.
    var draftEmailId: String?
    /// A submission was sent; its outcome may be unknown.
    var submissionAttempted = false
    /// A failed item's optimistic change still has to be rolled back.
    var rollbackPending = false

    init() {}

    init(_ json: String?) {
        self = json.flatMap { try? JSONDecoder().decode(Progress.self, from: Data($0.utf8)) } ?? Progress()
    }

    var encoded: String? {
        guard self != Progress() else { return nil }
        return (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) }
    }
}

extension MailboxRef {
    /// The Tarle Mail mailbox the reference belongs to.
    var ownerMailboxId: String {
        switch self {
        case .account(let mailboxId), .role(let mailboxId, _), .folder(let mailboxId, _): mailboxId
        }
    }
}

extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
