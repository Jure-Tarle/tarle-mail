import Foundation
import Testing
import TMJMAP
import TMModel
import TMStore
@testable import TMSync

/// Deterministic generator so a failing seed can be replayed.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) {
        state = seed &+ 0x9E37_79B9_7F4A_7C15
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Random server-side activity: new mail (sometimes in an existing thread), flags, moves, deletes, folder and
/// identity changes.
struct ChangeGenerator {
    var rng: SplitMix64
    var counter = 0
    var folders = [folder]

    init(seed: UInt64) {
        rng = SplitMix64(seed: seed)
    }

    var roles: [String] { [inbox, sent, drafts, archive, trash, junk] }

    mutating func anyMailbox() -> String {
        let all = roles + folders
        return all[Int.random(in: 0..<all.count, using: &rng)]
    }

    mutating func newEmail(_ server: FakeMailServer) {
        counter += 1
        let existing = server.emails
        let thread = !existing.isEmpty && Bool.random(using: &rng)
            ? existing[Int.random(in: 0..<existing.count, using: &rng)].threadId : nil
        let seconds = Double(Int.random(in: 0..<100_000, using: &rng)) + Double(counter) / 1_000
        let keywords: Set<Keyword> = Bool.random(using: &rng) ? [.seen] : []
        server.addEmail(email("e\(counter)", in: anyMailbox(), at: seconds, thread: thread, keywords: keywords))
    }

    mutating func apply(to server: FakeMailServer) {
        let emails = server.emails.sorted { $0.id < $1.id }
        let target = emails.isEmpty ? nil : emails[Int.random(in: 0..<emails.count, using: &rng)]
        switch Int.random(in: 0..<20, using: &rng) {
        case 0..<7:
            newEmail(server)
        case 7..<10:
            guard let target else { return }
            let keyword: Keyword = Bool.random(using: &rng) ? .seen : .flagged
            server.updateEmail(target.id) { email in
                if email.keywords.contains(keyword) { email.keywords.remove(keyword) } else { email.keywords.insert(keyword) }
            }
        case 10..<14:
            guard let target else { return }
            let destination = anyMailbox()
            server.updateEmail(target.id) { $0.mailboxIds = [destination] }
        case 14..<17:
            guard let target else { return }
            server.removeEmail(target.id)
        case 17:
            counter += 1
            let id = "mb1~f~new\(counter)"
            folders.append(id)
            server.addMailbox(mailbox(id))
        case 18:
            guard folders.count > 1 else { return }
            let index = Int.random(in: 0..<folders.count, using: &rng)
            if Bool.random(using: &rng) {
                server.renameMailbox(folders[index], to: "Renamed \(counter)")
            } else {
                server.removeMailbox(folders.remove(at: index))
            }
        default:
            counter += 1
            var identities = [identity]
            if Bool.random(using: &rng) {
                identities.append(Identity(id: IdentityID(mailboxId: account, address: "alias\(counter)@example.com"), name: "Alias", email: "alias\(counter)@example.com"))
            }
            server.setIdentities(identities)
        }
    }
}

/// The cache of `delta` must show what a fresh full sync shows, and everything it holds must be the server's truth.
func expectSameCache(delta: AccountStore, full: AccountStore, server: FakeMailServer, pageSize: Int) async throws {
    #expect(try await delta.mailboxes() == full.mailboxes())
    #expect(Set(try await delta.mailboxes()) == Set(server.mailboxList))
    #expect(try await delta.identities() == full.identities())
    for mailbox in server.mailboxList where mailbox.role != nil {
        let page = try await delta.emails(inMailbox: mailbox.id, limit: pageSize)
        #expect(page == (try await full.emails(inMailbox: mailbox.id, limit: pageSize)), "page of \(mailbox.id)")
        #expect(page.map(\.id) == server.topPage(mailbox.id, limit: pageSize), "server page of \(mailbox.id)")
    }
    for id in try await delta.allEmailIds() {
        #expect(try await delta.email(id: id) == server.email(id), "email \(id)")
    }
    for id in try await delta.allThreadIds() {
        #expect(try await delta.thread(id: id) == server.expectedThread(id), "thread \(id)")
    }
    for id in try await full.allThreadIds() {
        #expect(try await delta.thread(id: id) == full.thread(id: id), "thread \(id) against full sync")
    }
}

@Suite struct SyncPropertyTests {
    /// plans/03 S7 acceptance 1: random change sequences synced by delta give the cache of a full sync.
    @Test(arguments: 0..<30) func deltaSyncEqualsFullSync(seed: UInt64) async throws {
        let server = makeServer()
        var generator = ChangeGenerator(seed: seed)
        for _ in 0..<15 { generator.newEmail(server) }
        let pageSize = 4
        let device = try Harness(server: server, pageSize: pageSize, maxChanges: 3)
        #expect(await device.engine.sync().isUpToDate)

        for round in 0..<4 {
            for _ in 0..<Int.random(in: 1...15, using: &generator.rng) { generator.apply(to: server) }
            if seed % 5 == 0, round == 2 { server.dropChangeLog() }
            #expect(await device.engine.sync().isUpToDate, "round \(round)")
        }

        let fresh = try Harness(server: server, pageSize: pageSize)
        #expect(await fresh.engine.sync().isUpToDate)
        try await expectSameCache(delta: device.store, full: fresh.store, server: server, pageSize: pageSize)
    }
}

@Suite struct SyncEngineTests {
    @Test func initialSyncStoresMailboxesIdentitiesNewestPagesAndStates() async throws {
        let server = makeServer()
        for i in 0..<5 { server.addEmail(email("in\(i)", at: Double(i))) }
        server.addEmail(email("old-folder", in: folder, at: 1))
        let device = try Harness(server: server, pageSize: 3)

        #expect(await device.engine.sync().isUpToDate)
        #expect(try await device.store.mailboxes().count == 8)
        #expect(try await device.store.identities() == [identity])
        #expect(try await device.store.emails(inMailbox: inbox, limit: 10).map(\.id) == ["in4", "in3", "in2"])
        // Folders are not tracked until they are visible.
        #expect(try await device.store.email(id: "old-folder") == nil)
        #expect(try await device.store.syncState(for: "Email") == server.state)
        #expect(try await device.store.thread(id: "t-in4")?.emailIds == ["in4"])
    }

    @Test func deltaSyncAppliesChangesAndKeepsStatesInStep() async throws {
        let server = makeServer()
        server.addEmail(email("a", at: 1))
        server.addEmail(email("b", at: 2))
        let device = try Harness(server: server)
        #expect(await device.engine.sync().isUpToDate)

        server.updateEmail("a") { $0.keywords.insert(.seen) }
        server.removeEmail("b")
        server.addEmail(email("c", at: 3, thread: "t-a"))
        #expect(await device.engine.sync().isUpToDate)

        #expect(try await device.store.email(id: "a")?.keywords == [.seen])
        #expect(try await device.store.email(id: "b") == nil)
        #expect(try await device.store.thread(id: "t-b") == nil)
        #expect(try await device.store.thread(id: "t-a")?.emailIds == ["a", "c"])
        #expect(try await device.store.thread(id: "t-a")?.unreadCount == 1)
        #expect(try await device.store.syncState(for: "Email") == server.state)
        #expect(server.calls("snapshot") == 1)
    }

    @Test func aSyncWithoutChangesIsOneRequest() async throws {
        let device = try Harness()
        #expect(await device.engine.sync().isUpToDate)
        let before = device.server.allCalls.count
        #expect(await device.engine.sync().isUpToDate)
        #expect(device.server.allCalls.count == before + 1)
    }

    /// plans/03 S7 acceptance 2 and Q6 O8: `cannotCalculateChanges` triggers a controlled resync; queued outbox items
    /// and their optimistic effect survive it.
    @Test(arguments: [Set<FakeMailServer.Kind>([.email]), [.mailbox], [.thread], [.mailbox, .email, .thread]])
    func cannotCalculateChangesResyncsWithoutTouchingTheOutbox(kinds: Set<FakeMailServer.Kind>) async throws {
        let server = makeServer()
        for i in 0..<6 { server.addEmail(email("m\(i)", at: Double(i))) }
        let device = try Harness(server: server, pageSize: 4)
        #expect(await device.engine.sync().isUpToDate)

        server.setOffline(true)
        try await device.outbox.setKeywords(emailId: "m5", add: [.flagged])
        await device.outbox.process()
        server.setOffline(false)

        server.removeEmail("m4")
        server.addEmail(email("m9", at: 9))
        server.updateEmail("m5") { $0.keywords.insert(.seen) }
        server.forceCannotCalculate(kinds)
        #expect(await device.engine.sync().isUpToDate)
        server.forceCannotCalculate([])

        let queued = try await device.store.outbox()
        #expect(queued.count == 1)
        #expect(queued.first?.item.state == .pending)
        #expect(try await device.store.email(id: "m5")?.keywords == [.seen, .flagged])
        let fresh = try Harness(server: server, pageSize: 4)
        #expect(await fresh.engine.sync().isUpToDate)
        #expect(try await device.store.emails(inMailbox: inbox, limit: 4).map(\.id) == ["m9", "m5", "m3", "m2"])
        #expect(try await device.store.email(id: "m4") == nil)
        #expect(server.calls("snapshot") >= 2)
    }

    /// plans/03 S7 acceptance 4 and Q6 O9: 401 ends in authFailed, stops, and does not loop.
    @Test func unauthorizedStopsWithoutLooping() async throws {
        let network = TestNetwork()
        let device = try Harness(network: network)
        device.server.setUnauthorized(true)
        let updates = await device.engine.statusUpdates()

        await device.engine.start()
        #expect(try await eventually { await device.engine.status == .authFailed })
        let calls = device.server.allCalls.count
        await device.engine.requestSync()
        network.send(true)
        device.server.pushStateChange()
        #expect(await device.engine.sync() == .authFailed)
        try await Task.sleep(for: .milliseconds(50))
        #expect(device.server.allCalls.count == calls)
        #expect(device.sleep.recorded.isEmpty, "no retry is scheduled")

        var seen: [SyncStatus] = []
        for await status in updates {
            seen.append(status)
            if status == .authFailed { break }
        }
        #expect(seen == [.idle, .syncing, .authFailed])

        device.server.setUnauthorized(false)
        await device.engine.resumeAfterSignIn()
        #expect(try await eventually { await device.engine.status.isUpToDate })
    }

    @Test func revokedKeyOnTheEventSourceStopsSync() async throws {
        let device = try Harness()
        await device.engine.start()
        #expect(try await eventually { await device.engine.status.isUpToDate })
        device.server.failEventSources(.http(.unauthorized(body: Data())))
        #expect(try await eventually { await device.engine.status == .authFailed })
    }

    /// plans/03 S7 acceptance 3: an identity whose send right was revoked disappears after the next sync.
    @Test func revokedIdentityDisappearsAfterNextSync() async throws {
        let shared = Identity(id: IdentityID(mailboxId: "mb2", address: "team@example.com"), name: "Team", email: "team@example.com")
        let server = makeServer()
        server.setIdentities([identity, shared])
        let device = try Harness(server: server)
        #expect(await device.engine.sync().isUpToDate)
        #expect(try await device.store.identities().count == 2)

        server.setIdentities([identity])
        #expect(await device.engine.sync().isUpToDate)
        #expect(try await device.store.identities() == [identity])
        var draft = device.draft()
        draft.identityId = shared.id
        await #expect(throws: OutboxError.unknownIdentity) { try await device.outbox.send(draft) }
    }

    /// Q6 O1: without network the cache stays and the status is offline, not an error.
    @Test func offlineKeepsTheCacheAndRetriesWithBackoff() async throws {
        let server = makeServer()
        server.addEmail(email("a", at: 1))
        let device = try Harness(server: server)
        #expect(await device.engine.sync().isUpToDate)

        server.setOffline(true)
        #expect(await device.engine.sync() == .offline)
        #expect(await device.engine.sync() == .offline)
        #expect(try await device.store.email(id: "a") != nil)
        #expect(device.sleep.recorded == [.seconds(2), .seconds(4)])
    }

    @Test func serverErrorsBackOffAndRecover() async throws {
        let device = try Harness()
        for _ in 0..<3 { device.server.inject(.failing(.http(.server(status: 503, body: Data()))), into: "snapshot") }
        device.server.inject(.failing(.http(.rateLimited(retryAfter: .seconds(42)))), into: "snapshot")
        for _ in 0..<4 {
            guard case .error(.transient) = await device.engine.sync() else {
                Issue.record("expected a transient error")
                return
            }
        }
        #expect(device.sleep.recorded == [.seconds(2), .seconds(4), .seconds(8), .seconds(42)])
        #expect(await device.engine.sync().isUpToDate)
    }

    @Test func eventSourceAndNetworkChangesTriggerSync() async throws {
        let network = TestNetwork()
        let device = try Harness(network: network)
        await device.engine.start()
        #expect(try await eventually { await device.engine.status.isUpToDate })

        device.server.addEmail(email("pushed", at: 5))
        device.server.pushStateChange()
        #expect(try await eventually { try await device.store.email(id: "pushed") != nil })

        device.server.setOffline(true)
        network.send(false)
        #expect(try await eventually { await device.engine.status == .offline })
        device.server.setOffline(false)
        device.server.addEmail(email("reconnected", at: 6))
        network.send(true)
        #expect(try await eventually { try await device.store.email(id: "reconnected") != nil })
        await device.engine.stop()
    }

    @Test func visibleFolderGetsItsNewestPage() async throws {
        let server = makeServer()
        for i in 0..<3 { server.addEmail(email("f\(i)", in: folder, at: Double(i))) }
        let device = try Harness(server: server, pageSize: 2)
        #expect(await device.engine.sync().isUpToDate)
        #expect(try await device.store.emails(inMailbox: folder, limit: 5).isEmpty)

        await device.engine.setVisibleMailbox(folder)
        #expect(await device.engine.sync().isUpToDate)
        #expect(try await device.store.emails(inMailbox: folder, limit: 5).map(\.id) == ["f2", "f1"])

        server.updateEmail("f2") { $0.mailboxIds = [archive] }
        #expect(await device.engine.sync().isUpToDate)
        #expect(try await device.store.emails(inMailbox: folder, limit: 5).map(\.id) == ["f1", "f0"])
    }

    @Test func loadOlderPagesThroughAMailbox() async throws {
        let server = makeServer()
        for i in 0..<7 { server.addEmail(email("p\(i)", at: Double(i))) }
        let device = try Harness(server: server, pageSize: 3)
        #expect(await device.engine.sync().isUpToDate)

        #expect(try await device.engine.loadOlder(mailboxId: inbox) == 3)
        #expect(try await device.engine.loadOlder(mailboxId: inbox) == 1)
        #expect(try await device.engine.loadOlder(mailboxId: inbox) == 0)
        #expect(try await device.store.emails(inMailbox: inbox, limit: 10).map(\.id) == ["p6", "p5", "p4", "p3", "p2", "p1", "p0"])
        #expect(try await device.store.thread(id: "t-p0") != nil)
    }

    @Test func loadOlderFillsTheGapBehindAThreadSibling() async throws {
        let server = makeServer()
        // The newest message shares a thread with the oldest one, so the first pass caches the oldest message too.
        server.addEmail(email("e0", at: 0, thread: "shared"))
        for i in 1..<7 { server.addEmail(email("e\(i)", at: Double(i))) }
        server.addEmail(email("e7", at: 7, thread: "shared"))
        let device = try Harness(server: server, pageSize: 3)
        #expect(await device.engine.sync().isUpToDate)
        #expect(try await device.store.emails(inMailbox: inbox, limit: 10).map(\.id) == ["e7", "e6", "e5", "e0"])

        #expect(try await device.engine.loadOlder(mailboxId: inbox) == 3)
        #expect(try await device.engine.loadOlder(mailboxId: inbox) == 1)
        #expect(try await device.engine.loadOlder(mailboxId: inbox) == 0)
        #expect(try await device.store.emails(inMailbox: inbox, limit: 20).map(\.id) == (0..<8).reversed().map { "e\($0)" })
    }

    /// The storage limits drop old pages the user had scrolled to; scrolling down again must bring them back.
    @Test func loadOlderBringsBackWhatTheStorageLimitsDropped() async throws {
        let server = makeServer()
        for i in 0..<250 { server.addEmail(email("p\(i)", at: Double(i))) }
        let device = try Harness(server: server, pageSize: 100)
        #expect(await device.engine.sync().isUpToDate)
        while try await device.engine.loadOlder(mailboxId: inbox) > 0 {}
        #expect(try await device.store.emailCount(inMailbox: inbox) == 250)

        #expect(try await device.store.prune(mailboxId: inbox, keepDays: 30, maxCount: 2_000) == 150)
        #expect(try await device.engine.loadOlder(mailboxId: inbox) == 100)
        #expect(try await device.engine.loadOlder(mailboxId: inbox) == 50)
        #expect(try await device.store.emailCount(inMailbox: inbox) == 250)
    }

    @Test func loadOlderRestartsWhenThePageEndMovedAway() async throws {
        let server = makeServer()
        for i in 0..<8 { server.addEmail(email("m\(i)", at: Double(i))) }
        let device = try Harness(server: server, pageSize: 3)
        #expect(await device.engine.sync().isUpToDate)
        #expect(try await device.engine.loadOlder(mailboxId: inbox) == 3)

        // The page ended at m2, which now leaves the mailbox.
        server.updateEmail("m2") { $0.mailboxIds = [archive] }
        #expect(await device.engine.sync().isUpToDate)
        #expect(try await device.engine.loadOlder(mailboxId: inbox) == 1)
        #expect(try await device.engine.loadOlder(mailboxId: inbox) == 1)
        #expect(try await device.engine.loadOlder(mailboxId: inbox) == 0)
        #expect(try await device.store.emails(inMailbox: inbox, limit: 20).map(\.id) == ["m7", "m6", "m5", "m4", "m3", "m1", "m0"])
    }

    @Test func manyChangesArriveInPages() async throws {
        let server = makeServer()
        let device = try Harness(server: server, maxChanges: 2)
        #expect(await device.engine.sync().isUpToDate)
        for i in 0..<9 { server.addEmail(email("n\(i)", at: Double(i))) }
        #expect(await device.engine.sync().isUpToDate)
        #expect(try await device.store.emails(inMailbox: inbox, limit: 20).count == 9)
        #expect(server.calls("changes") > 3)
    }

    @Test func concurrentTriggersRunOnePassAtATime() async throws {
        let server = makeServer()
        for i in 0..<20 { server.addEmail(email("c\(i)", at: Double(i))) }
        let device = try Harness(server: server)
        async let first = device.engine.sync()
        async let second = device.engine.sync()
        async let third = device.engine.sync()
        let results = await [first, second, third]
        #expect(results.allSatisfy { $0.isUpToDate })
        #expect(server.calls("snapshot") == 1)
    }

    @Test func statusStreamShowsTheStateMachine() async throws {
        let device = try Harness()
        let updates = await device.engine.statusUpdates()
        _ = await device.engine.sync()
        var seen: [SyncStatus] = []
        for await status in updates {
            seen.append(status)
            if status.isUpToDate { break }
        }
        #expect(seen.count == 3)
        #expect(seen.prefix(2) == [.idle, .syncing])
    }
}
