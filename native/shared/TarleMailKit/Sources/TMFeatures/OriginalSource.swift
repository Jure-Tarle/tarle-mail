import Foundation
import TMModel

/// The raw RFC 5322 source of one message (View Original), as text for a monospaced view. It is never rendered: no
/// HTML is interpreted and nothing is loaded from it.
public struct OriginalSource: Equatable, Sendable {
    /// The largest part of the source that is kept as text; the rest is cut off and ``isTruncated`` says so.
    public static let maxBytes = 1_048_576

    public var emailId: String
    public var text: String
    /// The size of the whole source on disk, not only of ``text``.
    public var totalBytes: Int
    /// ``text`` stops at a line end before ``maxBytes``; saving the message still writes everything.
    public var isTruncated: Bool

    public init(emailId: String, text: String, totalBytes: Int, isTruncated: Bool) {
        self.emailId = emailId
        self.text = text
        self.totalBytes = totalBytes
        self.isTruncated = isTruncated
    }

    /// The first `maxBytes` of `file`, decoded as UTF-8 (invalid bytes become U+FFFD), cut at the last line end when
    /// the file is longer.
    static func read(_ file: URL, emailId: String, maxBytes: Int = maxBytes) throws -> OriginalSource {
        let total = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var data = try handle.read(upToCount: maxBytes) ?? Data()
        let isTruncated = total > data.count
        if isTruncated, let end = data.lastIndex(of: 0x0A) {
            data = data.prefix(through: end)
        }
        return OriginalSource(
            emailId: emailId, text: String(decoding: data, as: UTF8.self), totalBytes: max(total, data.count),
            isTruncated: isTruncated)
    }
}

extension ReaderModel {
    /// Downloads the message blob (`msg~<id>`) and returns the start of it as text. `emailId` defaults to the open
    /// message. The download is streamed to a temporary file that is gone again afterwards.
    public func loadOriginalSource(emailId: String? = nil) async throws -> OriginalSource {
        guard let id = emailId ?? self.emailId else { throw LoadFailure.notFound }
        let directory = FileManager.default.temporaryDirectory.appending(path: "TarleMailOriginal", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appending(path: "message.eml")
            try await downloadOriginal(emailId: id, to: file)
            return try await Task.detached { try OriginalSource.read(file, emailId: id) }.value
        } catch {
            throw LoadFailure(error)
        }
    }

    /// Writes the whole source of the message to `destination`, replacing a file that is there.
    public func saveOriginalSource(emailId: String? = nil, to destination: URL) async throws {
        guard let id = emailId ?? self.emailId else { throw LoadFailure.notFound }
        do {
            try await downloadOriginal(emailId: id, to: destination)
        } catch {
            throw LoadFailure(error)
        }
    }

    private func downloadOriginal(emailId: String, to file: URL) async throws {
        try await session.services.backend.downloadAttachment(
            blobId: BlobRef(kind: .message, id: emailId), name: "message.eml", type: "message/rfc822", to: file)
    }
}
