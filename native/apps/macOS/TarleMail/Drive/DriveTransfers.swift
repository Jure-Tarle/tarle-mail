import Foundation
import Observation
import TMFeatures
import TMModel
import TMServerAPI

/// The uploads and downloads of one account, shared by every window: one queue, so a restored queue runs once.
@MainActor
@Observable
final class DriveTransfers {
    let session: AccountSession
    let uploads: UploadQueueModel
    let downloads: DownloadModel
    @ObservationIgnored let access: UploadAccessStore
    /// Where Quick Look and drag-out files are downloaded to; emptied when the app starts.
    @ObservationIgnored let scratch: URL
    @ObservationIgnored private var isShutDown = false

    init(session: AccountSession, directory: URL, scratch: URL) {
        self.session = session
        self.scratch = scratch
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        access = UploadAccessStore(fileURL: directory.appending(path: "DriveUploadAccess.json"))
        uploads = UploadQueueModel(session: session, persistenceURL: directory.appending(path: "DriveUploads.json"))
        downloads = DownloadModel(session: session)
        // The access to the queued files comes back before the queue runs again.
        access.restore()
        access.prune(keeping: uploads.items.map(\.fileURL))
        uploads.start()
    }

    /// The account signed out: stops the uploads and downloads, releases the access to the user's files and removes the
    /// downloads of the scratch folder. The queue and bookmark files go with the account directory.
    func shutDown() {
        isShutDown = true
        uploads.shutDown()
        downloads.cancelAll()
        access.releaseAll()
        try? FileManager.default.removeItem(at: scratch)
    }

    /// Queues files and folders the user chose (Open panel, drop, paste).
    func upload(_ urls: [URL], into parentID: String?) async {
        guard !isShutDown else { return }
        access.retain(urls)
        await uploads.enqueue(urls, into: parentID)
    }

    /// Downloads `entry` into the scratch folder and answers the file, for Quick Look and for a drag to the Finder.
    /// The transfer shows in the transfer list while it runs and leaves it afterwards.
    func fetch(_ entry: DriveEntry) async throws -> URL {
        let folder = scratch.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appending(path: Self.safeName(entry.name))
        defer {
            // The destination is unique to this call, so it finds the transfer.
            for transfer in downloads.transfers where transfer.destination == destination { downloads.cancel(transfer.id) }
        }
        return try await downloads.fetch(entry, to: destination)
    }

    /// A file name without path separators, so a server name cannot leave the scratch folder.
    nonisolated static func safeName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "file" : cleaned
    }
}

/// The transfers of every account of the app.
@MainActor
final class DriveHub {
    private let environment: AppEnvironment
    private let scratch: URL
    private var accounts: [AccountID: DriveTransfers] = [:]

    init(environment: AppEnvironment, scratch: URL = FileManager.default.temporaryDirectory.appending(path: "TarleMailDrive")) {
        self.environment = environment
        self.scratch = scratch
        try? FileManager.default.removeItem(at: scratch)
    }

    func transfers(for session: AccountSession) -> DriveTransfers {
        if let existing = accounts[session.id], existing.session === session { return existing }
        let transfers = DriveTransfers(
            session: session, directory: environment.configuration.directory(for: session.id),
            scratch: Self.scratchFolder(of: session.id, in: scratch))
        accounts[session.id] = transfers
        return transfers
    }

    /// Stops the transfers of a signed-out account, removes its scratch downloads and forgets it.
    func shutDown(account: AccountID) {
        accounts.removeValue(forKey: account)?.shutDown()
        try? FileManager.default.removeItem(at: Self.scratchFolder(of: account, in: scratch))
    }

    /// Downloads for Quick Look and drag-out, one folder per account so sign-out can remove them.
    private static func scratchFolder(of account: AccountID, in root: URL) -> URL {
        let name = account.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "account"
        return root.appending(path: name.isEmpty ? "account" : name, directoryHint: .isDirectory)
    }
}
