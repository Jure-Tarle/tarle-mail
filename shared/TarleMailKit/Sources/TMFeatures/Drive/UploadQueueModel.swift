import Foundation
import Observation
import TMModel
import TMNetworking
import TMServerAPI
import UniformTypeIdentifiers

/// Why an upload stopped, in the terms the UI shows. A failed item stays in the queue for ``UploadQueueModel/retry(_:)``.
public enum UploadFailure: Hashable, Codable, Sendable {
    /// 413: the storage quota (or the file size limit) is used up.
    case quotaExceeded
    case offline
    case unauthorized
    case forbidden
    /// The file is gone, unreadable, or changed while it was sent.
    case fileUnavailable
    case rejected(String)
}

public enum UploadState: Hashable, Codable, Sendable {
    case queued
    case uploading
    /// Stopped by the user; the parts already on the server stay for ``UploadQueueModel/resume(_:)``.
    case paused
    case failed(UploadFailure)
    case done
}

public struct UploadItem: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var fileURL: URL
    public var name: String
    public var size: Int64
    /// Drive folder the file goes into; nil for the top level of My Files.
    public var parentID: String?
    public var state: UploadState
    /// Bytes the server holds, from the last progress report.
    public var sentBytes: Int64

    public var fraction: Double { size > 0 ? min(1, Double(sentBytes) / Double(size)) : (state == .done ? 1 : 0) }
}

/// The upload queue of plans/01 M8.3 and plans/02 I8.3: files and folders, two at a time, in the server's parts.
///
/// The queue is written to `persistenceURL` (JSON) on every change of state, so after a restart the items are back:
/// an upload that was running comes back queued and ``DriveUploader`` finds the open upload on the server by its
/// fingerprint, sending only the missing parts. The queue does not run by itself after a restart: call ``start()``.
///
/// Files inside `baseDirectory` (the app container, for files the app copied) are stored as paths relative to it, so
/// they are found again after the container moves (an iOS app update). Files elsewhere stay absolute. A queue written
/// before this, with absolute paths, is read as before; a path that no longer exists is looked up under
/// `baseDirectory` by its trailing path components, and the queue is written again in the new form.
@MainActor
@Observable
public final class UploadQueueModel {
    public static let maxConcurrent = 2

    /// Builds the transport that sends the parts of an upload, given the key of the account (the transport adds the
    /// `Authorization` header itself). Without one the parts go through the API client, in the process.
    public typealias TransportFactory = @Sendable (_ credential: Credential) -> any DriveUploadTransport

    public let session: AccountSession
    public private(set) var items: [UploadItem] = []
    /// A folder that could not be created while a folder upload was queued.
    public private(set) var lastError: LoadFailure?

    @ObservationIgnored private let persistenceURL: URL?
    @ObservationIgnored private let baseDirectory: URL?
    @ObservationIgnored private let transportFactory: TransportFactory?
    @ObservationIgnored private var runs: [UUID: Run] = [:]
    /// Uploaders whose upload is open on the server, so ``cancel(_:)`` can abort it.
    @ObservationIgnored private var uploaders: [UUID: DriveUploader] = [:]
    @ObservationIgnored private let completionSignal = ChangeSignal()
    @ObservationIgnored private var isShutDown = false

    private struct Run {
        var token = UUID()
        var task: Task<Void, Never>?
    }

    public init(
        session: AccountSession, persistenceURL: URL? = nil, baseDirectory: URL? = nil, transport: TransportFactory? = nil
    ) {
        self.session = session
        transportFactory = transport
        self.persistenceURL = persistenceURL
        self.baseDirectory = baseDirectory
        let restored = Self.restore(from: persistenceURL, base: baseDirectory)
        items = restored.items
        if restored.migrated { persist() }
    }

    // MARK: Derived state

    public var activeCount: Int { items.filter { $0.state == .uploading || $0.state == .queued }.count }

    /// Overall progress of the items that are not done, 0 to 1.
    public var fraction: Double {
        let open = items.filter { $0.state != .done }
        let total = open.reduce(Int64(0)) { $0 + $1.size }
        guard total > 0 else { return 0 }
        return Double(open.reduce(Int64(0)) { $0 + $1.sentBytes }) / Double(total)
    }

    /// Some upload hit the quota; the UI points the user to the trash or the storage.
    public var quotaExceeded: Bool { items.contains { $0.state == .failed(.quotaExceeded) } }

    /// Fires after each upload that finished.
    public func completions() -> AsyncStream<Void> {
        completionSignal.stream()
    }

    // MARK: Queue

    /// Runs what the queue holds: after a restart, and again after ``resumeAll()``.
    public func start() {
        pump()
    }

    /// Adds files and folders. A folder is created on the server and its content queued, recursively. A folder that
    /// cannot be created is reported through ``lastError`` and skipped.
    public func enqueue(_ urls: [URL], into parentID: String?) async {
        for url in urls {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                await enqueueFolder(url, into: parentID)
            } else {
                add(file: url, into: parentID)
            }
        }
        persist()
        pump()
    }

    private func enqueueFolder(_ url: URL, into parentID: String?) async {
        let created: DriveEntry
        do {
            created = try await session.services.api.drive.createFolder(name: url.lastPathComponent, parentID: parentID)
        } catch {
            lastError = LoadFailure(error)
            return
        }
        let children = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                await enqueueFolder(child, into: created.id)
            } else {
                add(file: child, into: created.id)
            }
        }
    }

    private func add(file url: URL, into parentID: String?) {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        items.append(UploadItem(
            id: UUID(), fileURL: url, name: url.lastPathComponent, size: size ?? 0, parentID: parentID,
            state: size == nil ? .failed(.fileUnavailable) : .queued, sentBytes: 0))
    }

    public func pause(_ id: UUID) {
        guard let index = index(of: id), items[index].state == .uploading || items[index].state == .queued else { return }
        let wasRunning = items[index].state == .uploading
        items[index].state = .paused
        // Cancelling the task (not the uploader) keeps the parts on the server.
        if wasRunning { stopRun(id) }
        persist()
        pump()
    }

    public func resume(_ id: UUID) {
        guard let index = index(of: id), items[index].state == .paused else { return }
        items[index].state = .queued
        persist()
        pump()
    }

    public func pauseAll() {
        for item in items { pause(item.id) }
    }

    public func resumeAll() {
        for item in items { resume(item.id) }
    }

    /// Runs a failed item again.
    public func retry(_ id: UUID) {
        guard let index = index(of: id), case .failed = items[index].state else { return }
        items[index].state = .queued
        items[index].sentBytes = 0
        persist()
        pump()
    }

    /// Takes the item out of the queue and aborts its upload on the server (best effort).
    public func cancel(_ id: UUID) async {
        guard let index = index(of: id) else { return }
        let uploader = uploaders[id]
        items.remove(at: index)
        stopRun(id)
        uploaders[id] = nil
        persist()
        pump()
        await uploader?.cancel()
    }

    public func clearFinished() {
        items.removeAll { $0.state == .done }
        persist()
    }

    /// Ends the queue for good: stops every run, forgets the items and never writes the queue file or starts an upload
    /// again. For sign-out, so nothing is written into the account directory after it is deleted. The queue file itself
    /// goes with that directory.
    public func shutDown() {
        isShutDown = true
        for id in Array(runs.keys) { stopRun(id) }
        uploaders = [:]
        items = []
    }

    /// Returns when nothing is running or waiting to run.
    public func waitUntilIdle() async {
        while let task = runs.values.first?.task {
            await task.value
        }
    }

    // MARK: Running

    private func index(of id: UUID) -> Int? {
        items.firstIndex { $0.id == id }
    }

    private func pump() {
        guard !isShutDown else { return }
        while runs.count < Self.maxConcurrent, let next = items.first(where: { $0.state == .queued && runs[$0.id] == nil }) {
            begin(next.id)
        }
    }

    private func begin(_ id: UUID) {
        guard let index = index(of: id) else { return }
        items[index].state = .uploading
        let item = items[index]
        let uploader = DriveUploader(
            api: session.services.api.drive, fileURL: item.fileURL, name: item.name,
            contentType: UTType(filenameExtension: item.fileURL.pathExtension)?.preferredMIMEType, parentID: item.parentID,
            transport: transportFactory?(session.credential.bearer))
        uploaders[id] = uploader
        var run = Run()
        let token = run.token
        run.task = Task { [weak self] in
            let reports = Task { [weak self] in
                for await progress in uploader.progress {
                    self?.record(progress, for: id, token: token)
                }
            }
            let result: Result<DriveEntry, any Error>
            do {
                result = .success(try await uploader.upload())
            } catch {
                result = .failure(error)
            }
            await reports.value
            self?.finish(id, token: token, result)
        }
        runs[id] = run
        persist()
    }

    private func stopRun(_ id: UUID) {
        runs[id]?.task?.cancel()
        runs[id] = nil
    }

    private func record(_ progress: DriveUploader.Progress, for id: UUID, token: UUID) {
        guard runs[id]?.token == token, let index = index(of: id) else { return }
        items[index].sentBytes = max(items[index].sentBytes, progress.sentBytes)
    }

    /// The end of a run. A run that was paused, cancelled or replaced meanwhile has no say any more.
    private func finish(_ id: UUID, token: UUID, _ result: Result<DriveEntry, any Error>) {
        guard runs[id]?.token == token, let index = index(of: id) else { return }
        runs[id] = nil
        switch result {
        case .success:
            items[index].state = .done
            items[index].sentBytes = items[index].size
            uploaders[id] = nil
            completionSignal.send()
        case .failure(let error):
            items[index].state = .failed(Self.failure(of: error))
        }
        persist()
        pump()
    }

    static func failure(of error: any Error) -> UploadFailure {
        if case APIError.other(.payloadTooLarge) = error { return .quotaExceeded }
        if error is DriveTransferError { return .fileUnavailable }
        switch LoadFailure(error) {
        case .offline: return .offline
        case .unauthorized: return .unauthorized
        case .forbidden: return .forbidden
        case .notFound: return .rejected(String(localized: "The folder is not available."))
        case .failed(let message): return .rejected(message)
        }
    }

    // MARK: Persistence

    /// An item as written to disk: the file as a path relative to the base directory when it lies inside, else absolute.
    private struct StoredItem: Codable {
        var id: UUID
        var fileURL: URL?
        var relativePath: String?
        var name: String
        var size: Int64
        var parentID: String?
        var state: UploadState
        var sentBytes: Int64
    }

    private func persist() {
        guard let persistenceURL, !isShutDown else { return }
        // Best effort: the next change writes the queue again.
        let open = items.filter { $0.state != .done }.map(stored)
        if let data = try? JSONEncoder().encode(open) {
            try? data.write(to: persistenceURL, options: .atomic)
        }
    }

    private func stored(_ item: UploadItem) -> StoredItem {
        var stored = StoredItem(
            id: item.id, fileURL: item.fileURL, relativePath: nil, name: item.name, size: item.size,
            parentID: item.parentID, state: item.state, sentBytes: item.sentBytes)
        if let baseDirectory, let relative = Self.relativePath(of: item.fileURL, in: baseDirectory) {
            stored.fileURL = nil
            stored.relativePath = relative
        }
        return stored
    }

    private static func relativePath(of file: URL, in base: URL) -> String? {
        for (file, base) in [(file.standardizedFileURL, base.standardizedFileURL),
                             (file.resolvingSymlinksInPath(), base.resolvingSymlinksInPath())] {
            let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
            if file.path.hasPrefix(prefix), file.path.count > prefix.count { return String(file.path.dropFirst(prefix.count)) }
        }
        return nil
    }

    /// `migrated` is true when an entry had an absolute path that was replaced or can now be written relative.
    private static func restore(from url: URL?, base: URL?) -> (items: [UploadItem], migrated: Bool) {
        guard let url, let data = try? Data(contentsOf: url),
            let saved = try? JSONDecoder().decode([StoredItem].self, from: data)
        else { return ([], false) }
        var migrated = false
        let items = saved.compactMap { entry -> UploadItem? in
            let file: URL
            if let relative = entry.relativePath, let base {
                file = base.appending(path: relative)
            } else if let absolute = entry.fileURL {
                file = relocated(absolute, in: base)
                if let base, file != absolute || relativePath(of: file, in: base) != nil { migrated = true }
            } else {
                return nil
            }
            var item = UploadItem(
                id: entry.id, fileURL: file, name: entry.name, size: entry.size, parentID: entry.parentID,
                state: entry.state, sentBytes: entry.sentBytes)
            // What was running when the app ended starts again; the server knows which parts it has.
            if item.state == .uploading { item.state = .queued }
            return item
        }
        return (items, migrated)
    }

    /// An absolute path from an older queue: kept when the file is still there, else looked up under `base` by its
    /// longest trailing run of path components (the container part of the path is what changes).
    private static func relocated(_ file: URL, in base: URL?) -> URL {
        guard let base, !FileManager.default.fileExists(atPath: file.path) else { return file }
        let components = file.standardizedFileURL.pathComponents.dropFirst()
        for start in components.indices.dropFirst() {
            let candidate = components[start...].reduce(base) { $0.appending(path: $1) }
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return file
    }
}
