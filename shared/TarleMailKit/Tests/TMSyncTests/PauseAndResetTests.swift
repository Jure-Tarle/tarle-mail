import Foundation
import Synchronization
import Testing
import TMJMAP
import TMModel
import TMStore
@testable import TMSync

/// Holds `snapshot()` and `changes()` of a pass while closed, so a test can pause, reset or sync with a pass in flight.
actor PassGate {
    private(set) var entered = 0
    private var closed = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func close() { closed = true }

    func open() {
        closed = false
        for waiter in waiters { waiter.resume() }
        waiters = []
    }

    func pass() async {
        entered += 1
        if closed { await withCheckedContinuation { waiters.append($0) } }
    }
}

struct GatedService: MailService {
    let base: FakeMailServer
    let gate: PassGate

    func snapshot() async throws -> ServerSnapshot {
        await gate.pass()
        return try await base.snapshot()
    }

    func changes(_ request: ChangesRequest) async throws -> ChangesResponse {
        await gate.pass()
        return try await base.changes(request)
    }

    func fetch(_ request: FetchRequest) async throws -> FetchResponse { try await base.fetch(request) }
    func queryEmailIds(_ queries: [EmailListQuery]) async throws -> [[String]] { try await base.queryEmailIds(queries) }
    func update(emailId: String, _ change: EmailChange) async throws -> SetOutcome { try await base.update(emailId: emailId, change) }
    func destroy(emailId: String) async throws -> SetOutcome { try await base.destroy(emailId: emailId) }
    func createDraft(_ draft: EmailDraft, messageId: String, destroying: [String]) async throws -> CreateOutcome {
        try await base.createDraft(draft, messageId: messageId, destroying: destroying)
    }
    func submit(identityId: IdentityID, emailId: String) async throws -> CreateOutcome {
        try await base.submit(identityId: identityId, emailId: emailId)
    }
    func lookupSend(messageId: String, draftEmailId: String?) async throws -> SendLookup {
        try await base.lookupSend(messageId: messageId, draftEmailId: draftEmailId)
    }
    func stateChanges(onFatalError: @escaping @Sendable (JMAPError) -> Void) -> AsyncStream<Void> {
        base.stateChanges(onFatalError: onFatalError)
    }
}

/// `pause()`, `resume()` and `resetCache()` (the shared replacement for the apps' stop/start and manual wipe code).
@Suite struct PauseAndResetTests {
    let server = makeServer()
    let store = try! AccountStore.inMemory()
    let gate = PassGate()
    let network = TestNetwork()
    let engine: SyncEngine

    init() {
        engine = SyncEngine(
            store: store, service: GatedService(base: server, gate: gate), network: network,
            sleep: ManualSleep().closure)
        server.addEmail(email("a", at: 1))
    }

    /// Waits until the number of passes the engine began (calls of `snapshot()` or `changes()`) reaches `count`.
    func waitForPasses(_ count: Int) async throws {
        #expect(try await eventually { await gate.entered >= count })
    }

    /// True once `snapshot()` was called `count` times and the engine is up to date.
    func fullSyncs(_ count: Int) async -> Bool {
        let upToDate = await engine.status.isUpToDate
        return server.calls("snapshot") == count && upToDate
    }

    func passCount() -> Int { server.calls("snapshot") + server.calls("changes") }

    @Test func pauseWaitsForTheRunningPass() async throws {
        await gate.close()
        await engine.start()
        try await waitForPasses(1)

        let finished = Mutex(false)
        let pausing = Task {
            await engine.pause()
            finished.withLock { $0 = true }
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!finished.withLock { $0 }, "pause must wait while the pass is in flight")

        await gate.open()
        await pausing.value
        #expect(await engine.status.isUpToDate)
        #expect(try await store.email(id: "a") != nil)
        #expect(try await store.syncState(for: SyncEngine.Key.email) != nil)
    }

    @Test func noPassRunsWhilePaused() async throws {
        await engine.start()
        #expect(try await eventually { await engine.status.isUpToDate })
        await engine.pause()
        let before = passCount()
        let subscribers = network.subscribers

        server.addEmail(email("b", at: 2))
        server.pushStateChange()
        network.send(true)
        await engine.requestSync()
        await engine.setVisibleMailbox(folder)
        await engine.start()
        try await Task.sleep(for: .milliseconds(100))

        #expect(passCount() == before)
        #expect(try await store.email(id: "b") == nil)
        #expect(network.subscribers == subscribers, "start() does not listen again while paused")
    }

    @Test func noRetryIsScheduledWhilePaused() async throws {
        let sleep = ManualSleep()
        let engine = SyncEngine(store: store, service: GatedService(base: server, gate: gate), sleep: sleep.closure)
        await gate.close()
        server.setOffline(true)
        await engine.start()
        try await waitForPasses(1)
        let pausing = Task { await engine.pause() }
        await gate.open()
        await pausing.value
        try await Task.sleep(for: .milliseconds(50))
        #expect(sleep.recorded.isEmpty)
    }

    @Test func resumeRunsOnePassAndListensAgain() async throws {
        await engine.start()
        #expect(try await eventually { await engine.status.isUpToDate })
        await engine.pause()
        server.addEmail(email("b", at: 2))
        let before = server.calls("changes")

        await engine.resume()
        #expect(try await eventually { try await store.email(id: "b") != nil })
        try await Task.sleep(for: .milliseconds(50))
        #expect(server.calls("changes") == before + 1)

        server.addEmail(email("c", at: 3))
        server.pushStateChange()
        #expect(try await eventually { try await store.email(id: "c") != nil }, "the event source is connected again")
        await engine.stop()
    }

    @Test func resumeOnAnEngineThatWasNeverPausedDoesNotRunAnotherPass() async throws {
        await engine.start()
        #expect(try await eventually { await engine.status.isUpToDate })
        let before = passCount()
        await engine.resume()
        try await Task.sleep(for: .milliseconds(50))
        #expect(passCount() == before)
        await engine.stop()
    }

    @Test func anExplicitSyncStillRunsWhilePaused() async throws {
        await engine.pause()
        #expect(await engine.sync().isUpToDate)
        #expect(try await store.email(id: "a") != nil)
        await engine.resume()
        await engine.stop()
    }

    @Test func resetCacheLeadsToAFullSyncAndKeepsTheOutbox() async throws {
        await engine.start()
        #expect(try await eventually { await engine.status.isUpToDate })
        #expect(server.calls("snapshot") == 1)
        let item = OutboxItem(payload: .delete(emailId: "gone"), createdAt: Date(timeIntervalSince1970: 1), state: .failed)
        try await store.enqueue(item)
        server.addEmail(email("b", at: 2))

        try await engine.resetCache()

        #expect(try await eventually { await fullSyncs(2) })
        #expect(Set(try await store.allEmailIds()) == ["a", "b"])
        #expect(try await store.mailboxes().count == server.mailboxList.count)
        #expect(try await store.identities() == [identity])
        #expect(try await store.outbox().map(\.item) == [item])

        server.addEmail(email("c", at: 3))
        server.pushStateChange()
        #expect(try await eventually { try await store.email(id: "c") != nil }, "live updates run again")
        await engine.stop()
    }

    @Test func resetCacheWaitsForARunningPassAndThenWipesWhatItWrote() async throws {
        await gate.close()
        await engine.start()
        try await waitForPasses(1)

        let resetting = Task { try await engine.resetCache() }
        try await Task.sleep(for: .milliseconds(50))
        let cached = try await store.allEmailIds()
        #expect(cached.isEmpty, "nothing is wiped or written until the pass in flight is out of the way")

        await gate.open()
        try await resetting.value
        #expect(try await eventually { await fullSyncs(2) })
        #expect(try await store.allEmailIds() == ["a"])
        await engine.stop()
    }

    @Test func resetCacheOnAPausedEngineStaysPausedUntilResumed() async throws {
        #expect(await engine.sync().isUpToDate)
        await engine.pause()

        try await engine.resetCache()
        try await Task.sleep(for: .milliseconds(50))
        #expect(try await store.allEmailIds().isEmpty)
        for key in [SyncEngine.Key.mailbox, SyncEngine.Key.email, SyncEngine.Key.thread] {
            #expect(try await store.syncState(for: key) == nil)
        }
        #expect(server.calls("snapshot") == 1)

        await engine.resume()
        #expect(try await eventually { await fullSyncs(2) })
        #expect(try await store.allEmailIds() == ["a"])
        await engine.stop()
    }
}
