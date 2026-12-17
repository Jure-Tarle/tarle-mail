import CryptoKit
import Foundation

/// Uploads one file to Drive in the server's parts and resumes an interrupted upload.
///
/// ``upload()`` asks the server to start the upload with a fingerprint of the file, so starting again after a
/// crash or a lost connection finds the open upload and sends only the parts the server does not have. The file is
/// read part by part through a `FileHandle`; only one part (at most the server's part size) is in memory.
/// A failed upload stays open for resuming; ``cancel()`` aborts it on the server.
public actor DriveUploader {
    public struct Progress: Hashable, Sendable {
        /// Bytes the server holds so far, including parts it had before this run.
        public var sentBytes: Int64
        public var totalBytes: Int64
        public var partsDone: Int
        public var parts: Int
    }

    /// Emits after the session is known and after every part. `sentBytes` never decreases. Ends with the upload.
    public nonisolated let progress: AsyncStream<Progress>

    private let api: DriveAPI
    private let fileURL: URL
    private let name: String
    private let contentType: String?
    private let parentID: String?
    private let transport: any DriveUploadTransport
    private let continuation: AsyncStream<Progress>.Continuation
    private var uploadID: String?
    private var cancelled = false

    /// `name` defaults to the file's name. `transport` sends the parts; the default sends them in the process.
    public init(
        api: DriveAPI, fileURL: URL, name: String? = nil, contentType: String? = nil, parentID: String? = nil,
        transport: (any DriveUploadTransport)? = nil
    ) {
        self.api = api
        self.transport = transport ?? DirectDriveUploadTransport(api: api)
        self.fileURL = fileURL
        self.name = name ?? fileURL.lastPathComponent
        self.contentType = contentType
        self.parentID = parentID
        let stream = AsyncStream.makeStream(of: Progress.self)
        progress = stream.stream
        continuation = stream.continuation
    }

    /// Runs the upload to the end and answers the stored item. Throws `CancellationError` after ``cancel()``.
    public func upload() async throws -> DriveEntry {
        defer { continuation.finish() }
        try checkCancelled()
        let size = try Self.fileSize(fileURL)
        let fingerprint = try Self.fingerprint(of: fileURL, name: name)
        let start = try await api.startUpload(
            name: name, size: size, contentType: contentType, parentID: parentID, fingerprint: fingerprint)
        let session: DriveUploadSession
        switch start {
        case .complete(let item):
            return item
        case .open(let opened):
            session = opened
        }
        uploadID = session.id
        try await abortIfCancelled()

        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            throw DriveTransferError.unreadableFile(String(describing: error))
        }
        defer { try? handle.close() }

        func length(of part: Int) -> Int64 {
            part < session.parts ? Int64(session.partSize) : size - Int64(session.parts - 1) * Int64(session.partSize)
        }
        var sent = (1...session.parts).filter(session.uploaded.contains).reduce(Int64(0)) { $0 + length(of: $1) }
        var done = session.uploaded.count
        continuation.yield(Progress(sentBytes: sent, totalBytes: size, partsDone: done, parts: session.parts))

        for part in 1...session.parts where !session.uploaded.contains(part) {
            try checkCancelled()
            try handle.seek(toOffset: UInt64(Int64(part - 1) * Int64(session.partSize)))
            let expected = length(of: part)
            guard let data = try handle.read(upToCount: Int(expected)), Int64(data.count) == expected else {
                throw DriveTransferError.unreadableFile("\(fileURL.lastPathComponent) changed while uploading")
            }
            do {
                try await transport.send(data, as: api.partTransfer(uploadID: session.id, part: part))
            } catch {
                // Cancelling aborts the upload under the part that was in flight.
                try checkCancelled()
                throw error
            }
            sent += expected
            done += 1
            continuation.yield(Progress(sentBytes: sent, totalBytes: size, partsDone: done, parts: session.parts))
        }

        try checkCancelled()
        let item: DriveEntry
        do {
            item = try await api.completeUpload(uploadID: session.id)
        } catch {
            try checkCancelled()
            throw error
        }
        uploadID = nil
        return item
    }

    /// Stops the upload and discards its parts on the server. Best effort: if the call fails, the server drops
    /// the open upload after three days without activity.
    public func cancel() async {
        guard !cancelled else { return }
        cancelled = true
        await abortOnServer()
    }

    private func checkCancelled() throws {
        if cancelled { throw CancellationError() }
    }

    /// Covers a `cancel()` that came while the upload was still starting.
    private func abortIfCancelled() async throws {
        guard cancelled else { return }
        await abortOnServer()
        throw CancellationError()
    }

    private func abortOnServer() async {
        guard let id = uploadID else { return }
        uploadID = nil
        try? await api.abortUpload(uploadID: id)
    }

    // MARK: Fingerprint

    static let fingerprintSampleBytes = 1024 * 1024

    /// SHA-256 over the first and last MiB of the file, its size and its name, as lowercase hex (64 characters,
    /// the server keeps at most 100). The same file gives the same value, so the server can match a resume.
    public static func fingerprint(of fileURL: URL, name: String) throws -> String {
        let size = try fileSize(fileURL)
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            throw DriveTransferError.unreadableFile(String(describing: error))
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        let sample = Int64(fingerprintSampleBytes)
        for offset in [Int64(0), max(0, size - sample)] {
            try handle.seek(toOffset: UInt64(offset))
            if let data = try handle.read(upToCount: Int(min(sample, size))) { hasher.update(data: data) }
        }
        hasher.update(data: Data("|\(size)|\(name)".utf8))
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func fileSize(_ url: URL) throws -> Int64 {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let size = (attributes[.size] as? NSNumber)?.int64Value else {
                throw DriveTransferError.unreadableFile(url.lastPathComponent)
            }
            return size
        } catch let error as DriveTransferError {
            throw error
        } catch {
            throw DriveTransferError.unreadableFile(String(describing: error))
        }
    }
}
