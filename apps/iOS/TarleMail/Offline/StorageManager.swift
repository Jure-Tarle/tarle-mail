import Foundation
import Observation
import TMFeatures
import TMModel
import TMStore

/// Keeps the mail cache inside the limits of ``StoragePreferences`` and deletes it on request (plans/02 I7.1, plans/04
/// Q6 O10). Only the local copy is touched: the server keeps everything, and the outbox keeps what has not been sent.
@MainActor
@Observable
final class StorageManager {
    /// Bytes of each account's cache directory, as last measured.
    private(set) var usage: [AccountID: Int64] = [:]

    @ObservationIgnored private let environment: AppEnvironment
    @ObservationIgnored private let preferences: StoragePreferences
    @ObservationIgnored private let cache: AttachmentCache
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var lastEnforced: [AccountID: Date] = [:]

    /// A pass that ran this recently is not repeated by the sync trigger.
    static let minimumInterval: TimeInterval = 600

    init(
        environment: AppEnvironment, preferences: StoragePreferences, cache: AttachmentCache = AttachmentCache(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.environment = environment
        self.preferences = preferences
        self.cache = cache
        self.now = now
    }

    /// The mailboxes whose mail counts against a limit: system folders and user folders, not the account roots.
    static func prunableMailboxIDs(_ mailboxes: [Mailbox]) -> [String] {
        mailboxes.compactMap { mailbox in
            guard let ref = MailboxRef(encoded: mailbox.id) else { return nil }
            if case .account = ref { return nil }
            return mailbox.id
        }
    }

    /// Drops the mail beyond the limits from every folder of the account. `force` skips the throttle (a changed limit).
    /// Returns how many mails left a folder.
    @discardableResult
    func enforce(_ session: AccountSession, force: Bool = false) async -> Int {
        let current = now()
        if !force, let last = lastEnforced[session.id], current.timeIntervalSince(last) < Self.minimumInterval { return 0 }
        lastEnforced[session.id] = current
        let store = session.services.store
        guard let mailboxes = try? await store.mailboxes() else { return 0 }
        let policy = preferences.policy
        var removed = 0
        for id in Self.prunableMailboxIDs(mailboxes) {
            removed += (try? await store.prune(mailboxId: id, keepDays: policy.keepDays, maxCount: policy.maxCount, now: current)) ?? 0
        }
        measure(session)
        return removed
    }

    /// Removes every cached mail of the account and fetches it again: the sync states are cleared, so the next pass is a
    /// full sync. Unsent messages stay in the outbox.
    func deleteLocalData(of session: AccountSession) async throws {
        let store = session.services.store
        for id in Self.prunableMailboxIDs(try await store.mailboxes()) {
            try await store.prune(mailboxId: id, keepDays: 0, maxCount: 0, now: now())
        }
        for key in ["Mailbox", "Email", "Thread"] { try await store.setSyncState(nil, for: key) }
        Self.removeAttachmentDownloads()
        cache.removeAll()
        measure(session)
        await session.services.engine.requestSync()
        session.notifyChanged()
    }

    /// Reads the size of the account's cache directory; the settings screen shows it.
    func measure(_ session: AccountSession) {
        let directory = environment.configuration.directory(for: session.id)
        usage[session.id] = Self.size(of: directory)
    }

    /// The attachments opened in Quick Look or shared sit in the temporary directory (`AttachmentLoader`).
    private static func removeAttachmentDownloads() {
        let temporary = FileManager.default.temporaryDirectory
        let entries = (try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? []
        for url in entries where url.lastPathComponent.hasPrefix("attachments-") { try? FileManager.default.removeItem(at: url) }
    }

    private static func size(of directory: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            let values = try? url.resourceValues(forKeys: Set(keys))
            total += Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        return total
    }
}
