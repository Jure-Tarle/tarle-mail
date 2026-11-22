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

    /// Queues files and folders the user chose (Open panel, drop, paste).
    func upload(_ urls: [URL], into parentID: String?) async {
        access.retain(urls)
        await uploads.enqueue(urls, into: parentID)
    }

    /// Downloads `entry` into the scratch folder and answers the file, for Quick Look and for a drag to the Finder.
    /// The transfer shows in the transfer list while it runs and leaves it afterwards.
    func fetch(_ entry: DriveEntry) async throws -> URL {
        let folder = scratch.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appending(path: Self.safeName(entry.name))
        let id = downloads.download(entry, to: destination)
        defer { downloads.cancel(id) }
        while true {
            guard let transfer = downloads.transfers.first(where: { $0.id == id }) else { throw CancellationError() }
            switch transfer.state {
            case .done: return destination
            case .failed(let failure): throw failure
            case .downloading, .paused: break
            }
            try await Task.sleep(for: .milliseconds(80))
        }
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
            session: session, directory: environment.configuration.directory(for: session.id), scratch: scratch)
        accounts[session.id] = transfers
        return transfers
    }
}
