import Foundation
import GRDB

/// Local cache of one Tarle Mail account: one SQLite database in the account's directory
/// (plans/03 section 4, `TMStore`). The server stays the source of truth; everything here can be rebuilt by syncing,
/// except queued outbox items.
public final class AccountStore: Sendable {
    public static let databaseFileName = "mail.sqlite"

    let database: any DatabaseWriter
    let changeHub = StoreChangeHub()
    private let directory: URL?

    /// Opens, or creates, the database of the account stored in `directory` and migrates it to the current schema.
    /// The directory is created if needed.
    public convenience init(directory: URL) throws {
        try Self.createDirectory(directory)
        let pool = try DatabasePool(path: directory.appending(path: Self.databaseFileName).path)
        try self.init(database: pool, directory: directory)
    }

    /// A store without files, for tests and previews.
    public static func inMemory() throws -> AccountStore {
        try AccountStore(database: DatabaseQueue(), directory: nil)
    }

    private init(database: any DatabaseWriter, directory: URL?) throws {
        try Schema.migrator.migrate(database)
        self.database = database
        self.directory = directory
    }

    /// Closes the database and deletes `mail.sqlite`, `-wal` and `-shm`, then the account directory if nothing else is in
    /// it. Used on sign-out. The store is unusable afterwards.
    public func destroy() throws {
        changeHub.finish()
        try database.close()
        guard let directory else { return }
        let fileManager = FileManager.default
        let databasePath = directory.appending(path: Self.databaseFileName).path
        for suffix in ["", "-wal", "-shm"] where fileManager.fileExists(atPath: databasePath + suffix) {
            try fileManager.removeItem(atPath: databasePath + suffix)
        }
        if try fileManager.contentsOfDirectory(atPath: directory.path).isEmpty {
            try fileManager.removeItem(at: directory)
        }
    }

    private static func createDirectory(_ directory: URL) throws {
        #if os(iOS)
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        let attributes: [FileAttributeKey: Any]? = nil
        #endif
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: attributes)
    }
}

/// How much mail stays cached per mailbox (plans/03 section 7, S6).
public struct RetentionPolicy: Hashable, Sendable {
    public var keepDays: Int
    public var maxCount: Int

    public init(keepDays: Int, maxCount: Int) {
        self.keepDays = keepDays
        self.maxCount = maxCount
    }

    /// The newest messages a mailbox keeps whatever their age (within `maxCount`): the first page of its list. Without
    /// them a folder with only old mail was emptied after a sync, also while the user was reading in it.
    public static let keepNewest = 100

    public static let macOS = RetentionPolicy(keepDays: 90, maxCount: 5_000)
    public static let iOS = RetentionPolicy(keepDays: 30, maxCount: 2_000)

    #if os(iOS)
    public static let platformDefault = iOS
    #else
    public static let platformDefault = macOS
    #endif
}
