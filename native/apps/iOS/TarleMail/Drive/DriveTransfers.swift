import Foundation
import Network
import Observation
import SwiftUI
import TMFeatures
import TMModel
import TMServerAPI

/// The uploads and downloads of one account: one queue for every scene.
///
/// Files the user picks are copied into the app container before they are queued (`staging`), so the queue can send
/// them after the picker's access is gone, and after a restart. The queue is written to the account directory and
/// started when the transfers are created, which the app does at launch for an account with Drive.
///
/// The parts of an upload go through a background `URLSession` (``DriveBackgroundSession``): the system keeps sending a
/// part while the app is suspended or ended, and wakes the app when it is done so the next part can follow. When the
/// app goes to the background the app also asks the system for a moment of time (`BackgroundWork`), which covers the
/// calls between two parts. After a restart the queue asks the server which parts it holds, so a part that finished
/// meanwhile is not sent again. An upload that stops shows as failed, and "Retry" sends only the missing parts. A debug
/// build with the fake server (`-uiTesting`) sends in the process: a background session cannot be faked.
@MainActor
@Observable
final class DriveTransfers {
    /// Above this many bytes a mobile connection is worth a question (plans/02 I8.3).
    nonisolated static let cellularNoticeBytes: Int64 = 50 * 1024 * 1024

    let session: AccountSession
    let uploads: UploadQueueModel
    let downloads: DownloadModel
    /// True while the device's current connection is expensive: mobile data or a personal hotspot.
    private(set) var isOnExpensiveNetwork = false

    @ObservationIgnored private let staging: URL
    @ObservationIgnored let scratch: URL
    /// Staging folders whose files are not queued yet; the clean-up leaves them.
    @ObservationIgnored private var pending: Set<URL> = []
    @ObservationIgnored private var background: BackgroundWork?
    @ObservationIgnored private var isShutDown = false
    @ObservationIgnored private var completionTask: Task<Void, Never>?
    @ObservationIgnored private let monitor = NWPathMonitor()

    init(session: AccountSession, directory: URL, scratch: URL, usesBackgroundSession: Bool = false) {
        self.session = session
        self.scratch = scratch
        staging = directory.appending(path: "DriveUploadFiles", directoryHint: .isDirectory)
        let partsFolder = directory.appending(path: "DriveUploadParts", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        // Staged files are stored relative to the staging folder, so the queue survives a move of the app container.
        var transport: UploadQueueModel.TransportFactory?
        if usesBackgroundSession {
            let account = session.id.rawValue
            transport = { BackgroundPartTransport(account: account, bearer: $0.bearerKey, partsDirectory: partsFolder) }
            Task { await DriveBackgroundSession.shared.removeStrayFiles(in: partsFolder) }
        }
        uploads = UploadQueueModel(
            session: session, persistenceURL: directory.appending(path: "DriveUploads.json"), baseDirectory: staging,
            transport: transport)
        downloads = DownloadModel(session: session)
        pruneStaging()
        uploads.start()
        let completions = uploads.completions()
        completionTask = Task { [weak self] in
            for await _ in completions { self?.pruneStaging() }
        }
        trackActivity()
        monitor.pathUpdateHandler = { [weak self] path in
            let expensive = path.isExpensive
            Task { @MainActor in self?.isOnExpensiveNetwork = expensive }
        }
        monitor.start(queue: DispatchQueue(label: "com.tarle.mail.drive.path"))
    }

    deinit {
        monitor.cancel()
        completionTask?.cancel()
    }

    /// The account signed out: stops the uploads and downloads and writes nothing more. The queue file and the staged
    /// copies go with the account directory.
    func shutDown() {
        isShutDown = true
        uploads.shutDown()
        downloads.cancelAll()
        completionTask?.cancel()
        monitor.cancel()
        endBackground()
        pending = []
        try? FileManager.default.removeItem(at: scratch)
    }

    // MARK: Upload

    /// Copies what the picker returned into the account's staging folder; the original is left alone, except a
    /// file the app itself wrote for this purpose (``DriveStaging/incoming``), which is moved.
    func stage(_ urls: [URL]) async throws -> [URL] {
        guard !isShutDown else { throw CancellationError() }
        let staging = staging
        let staged = try await Task.detached { try Self.copy(urls, into: staging) }.value
        pending.formUnion(staged.map { $0.deletingLastPathComponent() })
        return staged
    }

    /// Queues staged files and folders.
    func upload(_ staged: [URL], into parentID: String?) async {
        await uploads.enqueue(staged, into: parentID)
        pending.subtract(staged.map { $0.deletingLastPathComponent() })
        pruneStaging()
    }

    /// The user decided against the upload: the staged copies go.
    func discard(_ staged: [URL]) {
        pending.subtract(staged.map { $0.deletingLastPathComponent() })
        pruneStaging()
    }

    func cancelUpload(_ id: UUID) async {
        await uploads.cancel(id)
        pruneStaging()
    }

    func clearFinishedUploads() {
        uploads.clearFinished()
        pruneStaging()
    }

    /// Total size of staged files, for the notice on a mobile connection.
    nonisolated static func size(of urls: [URL]) -> Int64 {
        urls.reduce(Int64(0)) { total, url in
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey]
            guard let values = try? url.resourceValues(forKeys: keys) else { return total }
            if values.isDirectory == true {
                let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])
                let inside = (files?.allObjects as? [URL] ?? []).reduce(Int64(0)) {
                    $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                }
                return total + inside
            }
            return total + Int64(values.fileSize ?? 0)
        }
    }

    private nonisolated static func copy(_ urls: [URL], into staging: URL) throws -> [URL] {
        var staged: [URL] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let folder = staging.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            let copy = folder.appending(path: safeName(url.lastPathComponent))
            do {
                try FileManager.default.copyItem(at: url, to: copy)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
            if url.path.hasPrefix(DriveStaging.incoming.path) { try? FileManager.default.removeItem(at: url) }
            staged.append(copy)
        }
        return staged
    }

    /// Removes staging folders no queue item points into.
    private func pruneStaging() {
        let used = uploads.items.map(\.fileURL.path)
        let folders = (try? FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where !pending.contains(folder) {
            if !used.contains(where: { $0.hasPrefix(folder.path + "/") }) {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    // MARK: Background time

    /// Asks the system for time when the app leaves the foreground with uploads under way.
    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            if uploads.activeCount > 0, background == nil { background = BackgroundWork("Drive upload") }
        case .active:
            endBackground()
        default:
            break
        }
    }

    private func endBackground() {
        background?.end()
        background = nil
    }

    /// Gives the time back as soon as nothing is left to send.
    private func trackActivity() {
        withObservationTracking {
            _ = uploads.activeCount
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.uploads.activeCount == 0 { self.endBackground() }
                self.trackActivity()
            }
        }
    }

    // MARK: Download

    /// Downloads `entry` into the cache and answers the file, for Quick Look, "Save to Files" and the share sheet.
    /// The transfer shows in the transfer list while it runs and leaves it afterwards.
    func fetch(_ entry: DriveEntry) async throws -> URL {
        let folder = scratch.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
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

    /// A file name without path separators, so a server name cannot leave the folder it is saved in.
    nonisolated static func safeName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "file" : cleaned
    }
}

/// Where the app writes a picked photo or a camera shot before ``DriveTransfers/stage(_:)`` takes it over.
enum DriveStaging {
    static let incoming = URL.temporaryDirectory.appending(path: "TarleMailDriveIncoming", directoryHint: .isDirectory)

    /// A fresh file name inside ``incoming``.
    static func newFile(named name: String) throws -> URL {
        let folder = incoming.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return folder.appending(path: DriveTransfers.safeName(name))
    }
}

/// The transfers of every account of the app.
@MainActor
@Observable
final class DriveHub {
    @ObservationIgnored private let environment: AppEnvironment
    @ObservationIgnored private let scratch: URL
    @ObservationIgnored private var accounts: [AccountID: DriveTransfers] = [:]

    @ObservationIgnored private let usesBackgroundSession: Bool

    init(
        environment: AppEnvironment, scratch: URL = URL.cachesDirectory.appending(path: "TarleMailDrive", directoryHint: .isDirectory),
        usesBackgroundSession: Bool = false
    ) {
        self.environment = environment
        self.scratch = scratch
        self.usesBackgroundSession = usesBackgroundSession
        // What was downloaded for preview in an earlier run is not needed any more.
        try? FileManager.default.removeItem(at: scratch)
        try? FileManager.default.removeItem(at: DriveStaging.incoming)
    }

    func transfers(for session: AccountSession) -> DriveTransfers {
        if let existing = accounts[session.id], existing.session === session { return existing }
        let transfers = DriveTransfers(
            session: session, directory: environment.configuration.directory(for: session.id),
            scratch: Self.scratchFolder(of: session.id, in: scratch), usesBackgroundSession: usesBackgroundSession)
        accounts[session.id] = transfers
        return transfers
    }

    /// Downloads for preview and sharing, one folder per account so sign-out can remove them.
    private static func scratchFolder(of account: AccountID, in root: URL) -> URL {
        let name = account.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "account"
        return root.appending(path: name.isEmpty ? "account" : name, directoryHint: .isDirectory)
    }

    /// Brings the upload queues of the accounts back and running when the system relaunched the app for background
    /// session events: no scene exists then and the profile is not loaded, so the scope of the key decides.
    func resumeUploads(for sessions: [AccountSession]) {
        for session in sessions where session.account.scopes.contains(AccountFeatures.Scope.drive) { _ = transfers(for: session) }
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        for transfers in accounts.values { transfers.scenePhaseChanged(phase) }
    }

    /// Stops the transfers of a signed-out account and forgets them. Part uploads the system already holds (also those an
    /// earlier launch started) are cancelled by ``cancelBackgroundTasks(of:)``.
    func shutDown(account: AccountID) {
        accounts.removeValue(forKey: account)?.shutDown()
        try? FileManager.default.removeItem(at: Self.scratchFolder(of: account, in: scratch))
    }

    /// Cancels the background part uploads of the account; the system upload service holds the key of a task until it ends.
    func cancelBackgroundTasks(of account: AccountID) async {
        guard usesBackgroundSession else { return }
        await DriveBackgroundSession.shared.cancelTasks(ofAccount: account.rawValue)
    }
}
