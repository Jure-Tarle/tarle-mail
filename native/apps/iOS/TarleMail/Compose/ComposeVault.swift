import Foundation
import TMModel

/// The drafts being written, kept on this device (plans/02 I5.3). The composer writes its draft here a moment after
/// every change and when the app goes to the background, so the system ending the app loses nothing; the next start
/// opens the composer with it. The server copy comes from the outbox (autosave) and does not depend on this.
struct ComposeVault {
    struct Stored: Codable {
        var account: AccountID
        var draft: Draft
    }

    let directory: URL

    init(directory: URL = Self.defaultDirectory) {
        self.directory = directory
    }

    static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "TarleMail/ComposeDrafts", directoryHint: .isDirectory)
    }

    func write(_ draft: Draft, account: AccountID, id: UUID) {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        excludeFromBackup()
        guard let data = try? JSONEncoder().encode(Stored(account: account, draft: draft)) else { return }
        try? data.write(to: file(id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func read(_ id: UUID) -> Stored? {
        (try? Data(contentsOf: file(id))).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
    }

    func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: file(id))
    }

    /// Removes every draft of `account` and leaves the drafts of the other accounts. For sign-out.
    func removeAll(of account: AccountID) {
        for entry in unfinished(of: account) { remove(entry.id) }
    }

    /// A draft is local data of the account, not something to restore on another device from a backup.
    private func excludeFromBackup() {
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    /// Drafts of `account` that were still open, newest first.
    func unfinished(of account: AccountID) -> [(id: UUID, stored: Stored)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url -> (UUID, Stored)? in
            guard url.pathExtension == "json", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                let stored = read(id), stored.account == account
            else { return nil }
            return (id, stored)
        }.sorted { $0.1.draft.updatedAt > $1.1.draft.updatedAt }
    }

    private func file(_ id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString).json")
    }
}
