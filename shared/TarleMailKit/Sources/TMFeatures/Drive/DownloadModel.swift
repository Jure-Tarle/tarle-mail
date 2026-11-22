import Foundation
import Observation
import TMModel
import TMServerAPI

public enum DownloadState: Equatable, Sendable {
    case downloading
    /// Stopped by the user; the partial file stays for ``DownloadModel/resume(_:)``.
    case paused
    /// The partial file stays; ``DownloadModel/resume(_:)`` continues after it when the file did not change.
    case failed(LoadFailure)
    case done
}

public struct DownloadTransfer: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var itemID: String
    public var name: String
    public var destination: URL
    /// An email attachment is read through the attachment route.
    public var isAttachment: Bool
    public var state: DownloadState
    public var receivedBytes: Int64
    public var totalBytes: Int64
    /// Version of the file on the server, as reported while downloading; the key to resume.
    public var etag: String?

    public var fraction: Double { totalBytes > 0 ? min(1, Double(receivedBytes) / Double(totalBytes)) : (state == .done ? 1 : 0) }
}

/// Downloads of Drive files and attachments to a destination the caller chose (plans/01 M8.3, plans/02 I8.3: the
/// app cache for Quick Look and sharing, or a file the user picked). Progress per transfer, pause and resume by ETag.
@MainActor
@Observable
public final class DownloadModel {
    public let session: AccountSession
    public private(set) var transfers: [DownloadTransfer] = []

    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    /// Identifies the current run of a transfer, so a run that was paused and replaced cannot report any more.
    @ObservationIgnored private var tokens: [UUID: UUID] = [:]

    public init(session: AccountSession) {
        self.session = session
    }

    /// Starts downloading `entry` into `destination`, replacing the file there, or continuing it when `resumeETag`
    /// is the ETag of the bytes already in it.
    @discardableResult
    public func download(_ entry: DriveEntry, to destination: URL, resumeETag: String? = nil) -> UUID {
        let transfer = DownloadTransfer(
            id: UUID(), itemID: entry.id, name: entry.name, destination: destination, isAttachment: entry.source != nil,
            state: .downloading, receivedBytes: 0, totalBytes: entry.size, etag: resumeETag)
        transfers.append(transfer)
        run(transfer.id, resumeETag: resumeETag)
        return transfer.id
    }

    /// Continues a paused or failed transfer after the bytes on disk; starts over if the file changed on the server.
    public func resume(_ id: UUID) {
        guard let index = index(of: id) else { return }
        switch transfers[index].state {
        case .paused, .failed:
            transfers[index].state = .downloading
            run(id, resumeETag: transfers[index].etag)
        case .downloading, .done:
            break
        }
    }

    /// Stops the transfer and keeps the partial file for ``resume(_:)``.
    public func pause(_ id: UUID) {
        guard let index = index(of: id), transfers[index].state == .downloading else { return }
        transfers[index].state = .paused
        tasks[id]?.cancel()
        tasks[id] = nil
        tokens[id] = nil
    }

    /// Stops the transfer, deletes the partial file and drops the transfer from the list.
    public func cancel(_ id: UUID) {
        guard let index = index(of: id) else { return }
        let transfer = transfers.remove(at: index)
        tasks[id]?.cancel()
        tasks[id] = nil
        tokens[id] = nil
        if transfer.state != .done { try? FileManager.default.removeItem(at: transfer.destination) }
    }

    public func clearFinished() {
        transfers.removeAll { $0.state == .done }
    }

    /// Returns when no transfer is running.
    public func waitUntilIdle() async {
        while let task = tasks.values.first {
            await task.value
        }
    }

    private func index(of id: UUID) -> Int? {
        transfers.firstIndex { $0.id == id }
    }

    private func run(_ id: UUID, resumeETag: String?) {
        guard let transfer = transfers.first(where: { $0.id == id }) else { return }
        let api = session.services.api.drive
        let (reports, continuation) = AsyncStream.makeStream(of: DriveDownloadProgress.self)
        tasks[id]?.cancel()
        let token = UUID()
        tokens[id] = token
        let run = Task { [weak self] in
            let consumer = Task { [weak self] in
                for await progress in reports {
                    self?.record(progress, for: id)
                }
            }
            let outcome: Result<DriveDownloadResult, any Error>
            do {
                let report: @Sendable (DriveDownloadProgress) -> Void = { continuation.yield($0) }
                if transfer.isAttachment {
                    outcome = .success(try await api.downloadAttachment(
                        attachmentID: transfer.itemID, to: transfer.destination, resumeETag: resumeETag, progress: report))
                } else {
                    outcome = .success(try await api.download(
                        itemID: transfer.itemID, to: transfer.destination, resumeETag: resumeETag, progress: report))
                }
            } catch {
                outcome = .failure(error)
            }
            continuation.finish()
            await consumer.value
            self?.finish(id, token: token, outcome)
        }
        tasks[id] = run
    }

    private func record(_ progress: DriveDownloadProgress, for id: UUID) {
        guard let index = index(of: id), transfers[index].state == .downloading else { return }
        transfers[index].receivedBytes = progress.receivedBytes
        transfers[index].totalBytes = progress.totalBytes
        transfers[index].etag = progress.etag ?? transfers[index].etag
    }

    private func finish(_ id: UUID, token: UUID, _ outcome: Result<DriveDownloadResult, any Error>) {
        guard tokens[id] == token, let index = index(of: id), transfers[index].state == .downloading else { return }
        tasks[id] = nil
        tokens[id] = nil
        switch outcome {
        case .success(let result):
            transfers[index].state = .done
            transfers[index].receivedBytes = result.bytes
            transfers[index].totalBytes = result.bytes
            transfers[index].etag = result.etag ?? transfers[index].etag
        case .failure(let error):
            transfers[index].state = .failed(Self.failure(of: error))
        }
    }

    private static func failure(of error: any Error) -> LoadFailure {
        switch error {
        case DriveTransferError.fileChanged: .failed("The file changed on the server while it was downloaded.")
        case DriveTransferError.badRange, DriveTransferError.unreadableFile: .failed("The file could not be saved.")
        default: LoadFailure(error)
        }
    }
}
