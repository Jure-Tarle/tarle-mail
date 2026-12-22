import Foundation
import Testing
import TMFeatures
import TMModel
import TMStore
@testable import TarleMail

/// Settings › Storage: limits per folder and "Delete local data" (plans/01 M7.1, offline catalog O10).
@MainActor
@Suite("Storage")
struct StorageTests {
    private func defaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "StorageTests-\(UUID().uuidString)"))
    }

    private func mail(_ id: String, daysAgo: Double, box: String = "mb1~inbox", now: Date) -> EmailSummary {
        EmailSummary(
            id: id, threadId: "t-\(id)", mailboxIds: [box], keywords: [.seen], subject: id,
            receivedAt: now.addingTimeInterval(-daysAgo * 86_400))
    }

    // MARK: Limits

    @Test func theLimitsStartAtThePlatformDefaultAndKeepWhatWasSaved() throws {
        let store = try defaults()
        #expect(LocalDataLimits(store) == LocalDataLimits(keepDays: 90, maxCount: 5_000))
        LocalDataLimits(keepDays: 30, maxCount: 1_000).save(to: store)
        #expect(LocalDataLimits(store) == LocalDataLimits(keepDays: 30, maxCount: 1_000))
    }

    @Test func theLimitsRemoveTheOldestMailOfEachFolder() async throws {
        let store = try AccountStore.inMemory()
        let now = Date()
        try await store.upsertMailboxes(FakeMailbox.mailboxes())
        try await store.upsertEmails(
            (0..<6).map { mail("inbox\($0)", daysAgo: Double($0), now: now) }
                + [mail("old", daysAgo: 200, now: now), mail("sent0", daysAgo: 1, box: "mb1~sent", now: now)])
        let removed = try await LocalData.enforce(LocalDataLimits(keepDays: 90, maxCount: 3), on: store, now: now)
        #expect(removed == 4)
        let ids = Set(try await store.allEmailIds())
        #expect(ids == ["inbox0", "inbox1", "inbox2", "sent0"])
    }

    @Test func theEnforcerRunsOncePerIntervalUnlessForced() async throws {
        let (_, session) = try await signedInApp()
        var clock = Date()
        let enforcer = RetentionEnforcer(defaults: try defaults(), interval: 900, now: { clock })
        // The first page always stays, so the old mail has to come after it.
        try await session.services.store.upsertEmails(
            (0..<RetentionPolicy.keepNewest).map { mail("new\($0)", daysAgo: 0, now: clock) })
        try await session.services.store.upsertEmails([mail("ancient", daysAgo: 400, now: clock)])
        #expect(await enforcer.enforceIfDue(session) == 1)
        try await session.services.store.upsertEmails([mail("ancient2", daysAgo: 400, now: clock)])
        #expect(await enforcer.enforceIfDue(session) == 0)
        clock.addTimeInterval(901)
        #expect(await enforcer.enforceIfDue(session) == 1)
        try await session.services.store.upsertEmails([mail("ancient3", daysAgo: 400, now: clock)])
        #expect(await enforcer.enforceIfDue(session, force: true) == 1)
    }

    // MARK: Delete local data

    @Test func deletingLocalDataKeepsTheSignInAndTheOutboxAndLoadsTheMailAgain() async throws {
        let (app, session) = try await signedInApp()
        let store = session.services.store
        let waiting = OutboxItem(payload: .delete(emailId: "m4"), createdAt: Date(), state: .failed)
        try await store.enqueue(waiting)
        #expect(try await store.allEmailIds().contains("m1"))

        let model = StorageModel(session: session, directory: FileManager.default.temporaryDirectory)
        let following = Task { await model.follow() }
        defer { following.cancel() }
        #expect(await eventually { model.messageCount > 0 })
        #expect(await model.deleteLocalData())

        // The account is untouched: still open, key still stored, queued action still there.
        #expect(app.environment.session(for: session.id) === session)
        #expect(try app.environment.configuration.credentials.load(for: session.id) != nil)
        #expect(try await store.outbox().map(\.id).contains(waiting.id))
        // The mail comes back with the next pass, as a full sync.
        #expect(await eventually { (try await store.allEmailIds()).contains("m1") })
        #expect(try await store.mailboxes().contains { $0.id == "mb1~inbox" })
        #expect(await eventually { model.messageCount > 0 })
    }

    @Test func theCacheIsEmptyRightAfterTheWipe() async throws {
        let (_, session) = try await signedInApp()
        let store = session.services.store
        await session.pauseLiveUpdates()
        try await store.wipeCache()
        #expect(try await store.allEmailIds().isEmpty)
        #expect(try await store.allThreadIds().isEmpty)
        #expect(try await store.mailboxes().isEmpty)
        // No sync state is left, so the pass after the resume loads everything again.
        await session.resumeLiveUpdates()
        #expect(await eventually { (try await store.allEmailIds()).contains("m1") })
    }

    @Test func theDiskUsageAddsTheDatabaseFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "StorageTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(LocalData.diskUsage(in: directory) == 0)
        try Data(count: 1_000).write(to: directory.appending(path: AccountStore.databaseFileName))
        try Data(count: 200).write(to: directory.appending(path: AccountStore.databaseFileName + "-wal"))
        try Data(count: 50).write(to: directory.appending(path: "other.file"))
        #expect(LocalData.diskUsage(in: directory) == 1_200)
    }

    // MARK: Settings tabs

    @Test func theLocalTabsAreAlwaysThere() {
        #expect(SettingsTab.visible(for: nil).contains(.notifications))
        #expect(SettingsTab.visible(for: nil).contains(.storage))
    }
}
