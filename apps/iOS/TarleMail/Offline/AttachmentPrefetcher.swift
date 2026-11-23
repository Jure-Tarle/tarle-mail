import Foundation
import Network
import TMFeatures
import TMModel

/// Attachments kept on disk for offline reading (plans/02 I7.1): in the caches directory, so the system may reclaim them
/// and they are not backed up. `AttachmentLoader` looks here before it downloads.
struct AttachmentCache {
    let directory: URL

    init(directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "TarleMail/Attachments", directoryHint: .isDirectory))
    {
        self.directory = directory
    }

    /// `<account>/<blob>/<name>`; the server controls the blob id and the name, so each is one path component.
    func url(account: AccountID, blob: BlobRef, name: String) -> URL {
        directory.appending(path: Self.component(account.rawValue), directoryHint: .isDirectory)
            .appending(path: Self.component(blob.encoded), directoryHint: .isDirectory)
            .appending(path: Self.component(name))
    }

    func cached(account: AccountID, blob: BlobRef, name: String) -> URL? {
        let url = url(account: account, blob: blob, name: name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The messages the prefetcher already looked at, so a message without a download is not asked for again and again.
    /// Kept beside the files: clearing the cache clears it too.
    func looked(account: AccountID) -> Set<String> {
        guard let data = try? Data(contentsOf: lookedURL(account)) else { return [] }
        return Set((try? JSONDecoder().decode([String].self, from: data)) ?? [])
    }

    func setLooked(_ ids: some Sequence<String>, account: AccountID) {
        let url = lookedURL(account)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Array(ids)).write(to: url, options: .atomic)
    }

    private func lookedURL(_ account: AccountID) -> URL {
        directory.appending(path: Self.component(account.rawValue), directoryHint: .isDirectory).appending(path: "looked.json")
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Removes the cached attachments and the "looked at" list of one account. For sign-out.
    func remove(account: AccountID) {
        try? FileManager.default.removeItem(at: directory.appending(path: Self.component(account.rawValue), directoryHint: .isDirectory))
    }

    private static func component(_ text: String) -> String {
        let escaped = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "x"
        return escaped.isEmpty || escaped == "." || escaped == ".." ? "x" : escaped
    }
}

/// Downloads the attachments of recent inbox mail ahead of time, when the setting and the connection allow it, so they
/// open without a network (plans/02 I7.1: Wi-Fi only by default). Small files only, a few messages per pass, and a
/// message is looked at once.
@MainActor
final class AttachmentPrefetcher {
    /// Larger files wait until the user opens them.
    static let maximumFileSize = 5_000_000
    static let maximumMessagesPerPass = 10
    /// Only mail this young is worth having ready.
    static let recentWindow: TimeInterval = 3 * 86_400

    private let preferences: StoragePreferences
    private let cache: AttachmentCache
    private let connection: @MainActor () async -> StoragePreferences.Connection
    private let now: @Sendable () -> Date

    init(
        preferences: StoragePreferences, cache: AttachmentCache = AttachmentCache(),
        connection: @escaping @MainActor () async -> StoragePreferences.Connection = { await CurrentConnection.read() },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.preferences = preferences
        self.cache = cache
        self.connection = connection
        self.now = now
    }

    /// Fetches what is missing for the newest inbox mail of `session`. Returns how many files it stored.
    @discardableResult
    func prefetch(_ session: AccountSession) async -> Int {
        guard preferences.prefetch != .off, preferences.prefetch.allows(await connection()) else { return 0 }
        let store = session.services.store
        guard let mailboxes = try? await store.mailboxes() else { return 0 }
        let cutoff = now().addingTimeInterval(-Self.recentWindow)
        var looked = cache.looked(account: session.id)
        var stored = 0
        var visited = 0
        for inbox in mailboxes where inbox.role == .inbox {
            let emails = (try? await store.emails(inMailbox: inbox.id, limit: 30)) ?? []
            for email in emails where email.hasAttachment && email.receivedAt > cutoff && !looked.contains(email.id) {
                guard visited < Self.maximumMessagesPerPass else { break }
                visited += 1
                guard let detail = try? await session.services.backend.detail(emailId: email.id) else { continue }
                for attachment in detail.attachments where !attachment.isInline && attachment.size <= Self.maximumFileSize {
                    let name = AttachmentLoader.fileName(for: attachment)
                    let destination = cache.url(account: session.id, blob: attachment.blobId, name: name)
                    if FileManager.default.fileExists(atPath: destination.path) { continue }
                    try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    do {
                        try await session.services.backend.downloadAttachment(
                            blobId: attachment.blobId, name: name, type: attachment.type, to: destination)
                        stored += 1
                    } catch {
                        // Not looked at for good: the next pass tries again.
                        try? FileManager.default.removeItem(at: destination)
                        continue
                    }
                }
                looked.insert(email.id)
            }
        }
        cache.setLooked(looked, account: session.id)
        return stored
    }
}

/// What kind of connection the device has right now.
enum CurrentConnection {
    static func read() async -> StoragePreferences.Connection {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            let once = Once()
            monitor.pathUpdateHandler = { path in
                guard once.first() else { return }
                monitor.cancel()
                continuation.resume(returning: classify(path))
            }
            monitor.start(queue: DispatchQueue(label: "com.tarle.mail.connection"))
        }
    }

    /// Low Data Mode never prefetches, whatever the interface.
    static func classify(_ path: NWPath) -> StoragePreferences.Connection {
        guard path.status == .satisfied, !path.isConstrained else { return .none }
        if path.isExpensive { return .cellular }
        return path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) ? .wifi : .cellular
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false

        func first() -> Bool {
            lock.withLock {
                defer { done = true }
                return !done
            }
        }
    }
}
