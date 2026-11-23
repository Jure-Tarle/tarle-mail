import Foundation
import Observation
import TMFeatures
import TMModel
import TMStore

/// How much mail one folder keeps in the cache of this Mac (plans/01 M7.1, plans/03 section 7 S6). The limits apply to
/// every folder of every account; the server is not touched.
struct LocalDataLimits: Equatable {
    static let keepDaysKey = "storage.keepDays"
    static let maxCountKey = "storage.maxCount"
    static let dayChoices = [30, 90, 180, 365]
    static let countChoices = [1_000, 2_500, 5_000, 10_000, 25_000]

    var keepDays: Int
    var maxCount: Int

    static let standard = LocalDataLimits(keepDays: RetentionPolicy.macOS.keepDays, maxCount: RetentionPolicy.macOS.maxCount)

    init(keepDays: Int, maxCount: Int) {
        self.keepDays = keepDays
        self.maxCount = maxCount
    }

    init(_ defaults: UserDefaults = .standard) {
        let days = defaults.integer(forKey: Self.keepDaysKey)
        let count = defaults.integer(forKey: Self.maxCountKey)
        self.init(
            keepDays: days > 0 ? days : Self.standard.keepDays, maxCount: count > 0 ? count : Self.standard.maxCount)
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(keepDays, forKey: Self.keepDaysKey)
        defaults.set(maxCount, forKey: Self.maxCountKey)
    }
}

/// The cache work of the Storage tab: limits per folder and "Delete local data".
enum LocalData {
    /// The keys of the sync engine's JMAP states (`SyncEngine.Key`); without them the next pass is a full sync.
    static let syncStateKeys = ["Mailbox", "Email", "Thread"]

    /// Removes the oldest mail beyond the limits from every folder of `store`. Returns how many messages left a folder.
    @discardableResult
    static func enforce(_ limits: LocalDataLimits, on store: AccountStore, now: Date = Date()) async throws -> Int {
        var removed = 0
        for mailbox in try await store.mailboxes() {
            removed += try await store.prune(
                mailboxId: mailbox.id, keepDays: limits.keepDays, maxCount: limits.maxCount, now: now)
        }
        return removed
    }

    /// Empties the mail cache and forgets the sync states, so the next pass loads everything again. The outbox stays:
    /// its items exist nowhere else. The key and the account stay as they are.
    static func wipeCache(of store: AccountStore) async throws {
        try await store.deleteEmails(ids: try await store.allEmailIds())
        try await store.deleteThreads(ids: try await store.allThreadIds())
        try await store.deleteMailboxes(ids: try await store.mailboxes().map(\.id))
        try await store.deleteIdentities(ids: try await store.identities().map(\.id))
        for key in syncStateKeys { try await store.setSyncState(nil, for: key) }
    }

    /// Bytes the database of the account takes on disk (data, write-ahead log and shared memory).
    static func diskUsage(in directory: URL) -> Int64 {
        let names = [AccountStore.databaseFileName, AccountStore.databaseFileName + "-wal", AccountStore.databaseFileName + "-shm"]
        return names.reduce(into: Int64(0)) { total, name in
            let size = try? directory.appending(path: name).resourceValues(forKeys: [.fileSizeKey]).fileSize
            total += Int64(size ?? 0)
        }
    }
}

/// Applies the limits while the app runs: after sync passes that wrote mail (at most every fifteen minutes per
/// account) and at once when the limits change.
@MainActor
final class RetentionEnforcer {
    private let defaults: UserDefaults
    private let interval: TimeInterval
    private let now: () -> Date
    private var lastRun: [AccountID: Date] = [:]

    init(defaults: UserDefaults = .standard, interval: TimeInterval = 15 * 60, now: @escaping () -> Date = { Date() }) {
        self.defaults = defaults
        self.interval = interval
        self.now = now
    }

    /// Runs when the last run was long enough ago, or `force` is set. Returns how many messages were removed.
    @discardableResult
    func enforceIfDue(_ session: AccountSession, force: Bool = false) async -> Int {
        let current = now()
        if !force, let last = lastRun[session.id], current.timeIntervalSince(last) < interval { return 0 }
        lastRun[session.id] = current
        let removed = try? await LocalData.enforce(LocalDataLimits(defaults), on: session.services.store, now: current)
        return removed ?? 0
    }

    func forget(_ id: AccountID) {
        lastRun[id] = nil
    }
}

/// What the Storage tab shows for one account and what "Delete local data" does to it.
@MainActor
@Observable
final class StorageModel {
    let session: AccountSession
    private let directory: URL
    private(set) var diskBytes: Int64 = 0
    private(set) var messageCount = 0
    private(set) var queuedCount = 0
    private(set) var isDeleting = false
    private(set) var failure: String?

    init(session: AccountSession, directory: URL) {
        self.session = session
        self.directory = directory
    }

    /// Shows the current numbers and keeps them current while the cache changes (a sync pass, "Delete local data").
    func follow() async {
        let changes = session.changes(of: [.emails(), .outbox])
        await reload()
        for await _ in changes { await reload() }
    }

    func reload() async {
        let store = session.services.store
        messageCount = (try? await store.allEmailIds().count) ?? messageCount
        queuedCount = (try? await store.outbox().count) ?? queuedCount
        diskBytes = LocalData.diskUsage(in: directory)
    }

    /// Deletes the cached mail of the account and loads it again. Returns false when the cache could not be emptied.
    @discardableResult
    func deleteLocalData() async -> Bool {
        guard !isDeleting else { return false }
        isDeleting = true
        failure = nil
        defer { isDeleting = false }
        await session.pauseLiveUpdates()
        do {
            try await LocalData.wipeCache(of: session.services.store)
        } catch {
            failure = String(localized: "The local data could not be deleted.")
            await session.resumeLiveUpdates()
            return false
        }
        session.notifyChanged()
        await session.resumeLiveUpdates()
        await reload()
        return true
    }
}
