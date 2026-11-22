import Foundation
import TMNetworking

extension DriveAPI {
    /// Bytes asked for per request. The body of one answer is held in memory, never the whole file.
    public static let downloadChunkBytes = 8 * 1024 * 1024

    /// Downloads a file into `destination` with ranged requests, appending to the file chunk by chunk.
    ///
    /// Without `resumeETag` the destination is replaced. With the ETag a previous call reported through `progress`,
    /// the bytes already in the file are kept and the download continues after them. A different ETag on the server
    /// (the file changed) restarts from the beginning once; a second change throws ``DriveTransferError/fileChanged``.
    /// A failed or cancelled call leaves the partial file in place for the next resume.
    @discardableResult
    public func download(
        itemID: String,
        to destination: URL,
        resumeETag: String? = nil,
        progress: (@Sendable (DriveDownloadProgress) -> Void)? = nil
    ) async throws -> DriveDownloadResult {
        try await download(
            path: ["api", "v1", "drive", "items", itemID, "content"], to: destination, resumeETag: resumeETag,
            chunkBytes: Self.downloadChunkBytes, progress: progress)
    }

    /// Same as ``download(itemID:to:resumeETag:progress:)`` for an email attachment, by attachment id.
    @discardableResult
    public func downloadAttachment(
        attachmentID: String,
        to destination: URL,
        resumeETag: String? = nil,
        progress: (@Sendable (DriveDownloadProgress) -> Void)? = nil
    ) async throws -> DriveDownloadResult {
        try await download(
            path: ["api", "v1", "drive", "attachments", attachmentID, "content"], to: destination, resumeETag: resumeETag,
            chunkBytes: Self.downloadChunkBytes, progress: progress)
    }

    @discardableResult
    func download(
        path: [String],
        to destination: URL,
        resumeETag: String?,
        chunkBytes: Int,
        progress: (@Sendable (DriveDownloadProgress) -> Void)?
    ) async throws -> DriveDownloadResult {
        let files = FileManager.default
        var offset: Int64 = 0
        if resumeETag != nil, let size = try? files.attributesOfItem(atPath: destination.path)[.size] as? Int64 {
            offset = size
        }
        let resumedFrom = offset
        if offset == 0, !files.createFile(atPath: destination.path, contents: nil) {
            throw DriveTransferError.unreadableFile(destination.path)
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: destination)
            try handle.seek(toOffset: UInt64(offset))
        } catch {
            throw DriveTransferError.unreadableFile(String(describing: error))
        }
        defer { try? handle.close() }

        var expectedETag = resumeETag
        var restarted = false
        var kept = resumedFrom
        while true {
            let http: HTTPResponse
            do {
                http = try await client.perform(
                    .get, path, query: [URLQueryItem(name: "download", value: "1")],
                    headers: ["Accept": "*/*", "Range": "bytes=\(offset)-\(offset + Int64(chunkBytes) - 1)"],
                    maxResponseBytes: chunkBytes + 1024)
            } catch APIError.other(.client(416, _)) where offset == 0 {
                // An empty file has no satisfiable range.
                progress?(DriveDownloadProgress(receivedBytes: 0, totalBytes: 0, etag: expectedETag))
                return DriveDownloadResult(bytes: 0, etag: expectedETag, resumedFrom: 0)
            }

            let etag = http.header("etag")
            if let known = expectedETag, let etag, etag != known {
                // The file changed since the bytes on disk were written.
                if restarted { throw DriveTransferError.fileChanged }
                restarted = true
                try handle.truncate(atOffset: 0)
                try handle.seek(toOffset: 0)
                offset = 0
                kept = 0
                expectedETag = nil
                continue
            }
            expectedETag = etag ?? expectedETag

            let total: Int64
            switch http.status {
            case 206:
                guard let range = ContentRange(http.header("content-range")), range.start == offset else {
                    throw DriveTransferError.badRange(http.header("content-range") ?? "missing Content-Range")
                }
                total = range.total
            case 200:
                // The server ignored the range and sent the whole file; it replaces what is on disk.
                if offset != 0 {
                    try handle.truncate(atOffset: 0)
                    try handle.seek(toOffset: 0)
                    offset = 0
                    kept = 0
                }
                total = Int64(http.body.count)
            default:
                throw APIError.other(.server(status: http.status, body: Data()))
            }
            guard !http.body.isEmpty || total == offset else {
                throw DriveTransferError.badRange("empty answer before the end of the file")
            }
            try handle.write(contentsOf: http.body)
            offset += Int64(http.body.count)
            progress?(DriveDownloadProgress(receivedBytes: offset, totalBytes: total, etag: expectedETag))
            if offset >= total {
                return DriveDownloadResult(bytes: offset, etag: expectedETag, resumedFrom: kept)
            }
        }
    }
}

/// `Content-Range: bytes 0-99/1000`.
private struct ContentRange {
    let start: Int64
    let total: Int64

    init?(_ header: String?) {
        guard let header, header.hasPrefix("bytes ") else { return nil }
        let parts = header.dropFirst("bytes ".count).split(separator: "/", maxSplits: 1)
        guard parts.count == 2, let total = Int64(parts[1]),
            let start = parts[0].split(separator: "-").first.flatMap({ Int64($0) })
        else { return nil }
        self.start = start
        self.total = total
    }
}
