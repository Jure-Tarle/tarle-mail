import Foundation
import Synchronization
import Testing
import TMNetworking
@testable import TMServerAPI

/// Answers every request through a closure and records it.
private final class ScriptedHTTP: HTTPClient {
    let requests = Mutex<[HTTPRequest]>([])
    private let handler: @Sendable (HTTPRequest) async throws -> HTTPResponse

    init(_ handler: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse) {
        self.handler = handler
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.withLock { $0.append(request) }
        return try await handler(request)
    }

    var recorded: [HTTPRequest] { requests.withLock { $0 } }

    var client: ServerAPIClient {
        ServerAPIClient(baseURL: URL(string: "https://drive.test")!, credential: Credential(bearerKey: "k"), http: self)
    }
}

private func json(_ text: String, status: Int = 200) -> HTTPResponse {
    HTTPResponse(status: status, headers: ["content-type": "application/json"], body: Data(text.utf8))
}

private func query(_ request: HTTPRequest, _ name: String) -> String? {
    URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
}

private func collect(_ stream: AsyncStream<DriveUploader.Progress>) async -> [DriveUploader.Progress] {
    var events: [DriveUploader.Progress] = []
    for await event in stream { events.append(event) }
    return events
}

private func scratchFile(_ content: Data) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("drive-test-\(UUID().uuidString)")
    try content.write(to: url)
    return url
}

private let itemJSON = #"""
{"item":{"id":"drv_9","kind":"file","name":"data.bin","size":10,"contentType":"application/octet-stream","parentId":null,
 "ownerId":"usr_1","ownerName":"Anna","ownerHasAvatar":false,"role":"owner","shared":false,"linkToken":null,"trashedAt":null,
 "updatedAt":"2026-11-02T10:00:00.000Z"}}
"""#

// MARK: Upload

@Suite struct DriveUploaderTests {
    private let content = Data("0123456789".utf8)

    /// Server that splits the 10 byte file into parts of 4 bytes and already has `uploaded`.
    private func server(uploaded: [Int], onPart: @escaping @Sendable (Int) async -> Void = { _ in }) -> ScriptedHTTP {
        ScriptedHTTP { request in
            switch (request.method, request.url.path) {
            case (.post, "/api/v1/drive/upload"):
                return json(#"{"id":"upl_1","partSize":4,"parts":3,"uploaded":\#(uploaded),"resumed":true}"#)
            case (.put, "/api/v1/drive/upload/upl_1"):
                let part = Int(query(request, "part") ?? "") ?? 0
                await onPart(part)
                return json(#"{"partNumber":\#(part),"etag":"etag\#(part)"}"#)
            case (.post, "/api/v1/drive/upload/upl_1"):
                return json(itemJSON)
            case (.delete, "/api/v1/drive/upload/upl_1"):
                return json(#"{"ok":true}"#)
            default:
                throw HTTPError.notFound(body: Data())
            }
        }
    }

    @Test func skipsUploadedPartsAndCompletesOnce() async throws {
        let file = try scratchFile(content)
        defer { try? FileManager.default.removeItem(at: file) }
        let http = server(uploaded: [2])
        let uploader = DriveUploader(api: http.client.drive, fileURL: file, name: "data.bin", parentID: "drv_f")
        let progress = Task { await collect(uploader.progress) }

        let item = try await uploader.upload()
        let events = await progress.value

        #expect(item.id == "drv_9")
        let calls = http.recorded
        let parts = calls.filter { $0.method == .put }
        #expect(parts.compactMap { query($0, "part") } == ["1", "3"])
        #expect(parts.map(\.body) == [Data("0123".utf8), Data("89".utf8)])
        #expect(parts.allSatisfy { $0.idempotent && $0.headers["Content-Type"] == "application/octet-stream" })
        #expect(calls.filter { $0.method == .post && $0.url.path == "/api/v1/drive/upload/upl_1" }.count == 1)
        #expect(calls.filter { $0.method == .delete }.isEmpty)
        #expect(calls.map(\.method) == [.post, .put, .put, .post])

        let start = try #require(calls.first)
        let startBody = try #require(start.body)
        let body = try #require(try JSONSerialization.jsonObject(with: startBody) as? [String: Any])
        #expect(body["name"] as? String == "data.bin" && body["size"] as? Int == 10 && body["parentId"] as? String == "drv_f")
        #expect(body["fingerprint"] as? String == (try DriveUploader.fingerprint(of: file, name: "data.bin")))

        // Part 2 (4 bytes) was there already; then +4 and +2.
        #expect(events.map(\.sentBytes) == [4, 8, 10])
        #expect(events.map(\.partsDone) == [1, 2, 3])
        #expect(events.allSatisfy { $0.totalBytes == 10 && $0.parts == 3 })
    }

    @Test func freshUploadSendsEveryPartInOrder() async throws {
        let file = try scratchFile(content)
        defer { try? FileManager.default.removeItem(at: file) }
        let http = server(uploaded: [])
        let uploader = DriveUploader(api: http.client.drive, fileURL: file)
        let progress = Task { await collect(uploader.progress) }
        _ = try await uploader.upload()
        let events = await progress.value
        #expect(http.recorded.filter { $0.method == .put }.compactMap { query($0, "part") } == ["1", "2", "3"])
        #expect(events.map(\.sentBytes) == [0, 4, 8, 10])
        #expect(zip(events, events.dropFirst()).allSatisfy { $0.sentBytes <= $1.sentBytes })
    }

    @Test func emptyFileIsStoredByTheStartCall() async throws {
        let file = try scratchFile(Data())
        defer { try? FileManager.default.removeItem(at: file) }
        let http = ScriptedHTTP { _ in json(#"{"item":\#(itemJSON.dropFirst(8).dropLast()),"complete":true}"#) }
        let item = try await DriveUploader(api: http.client.drive, fileURL: file).upload()
        #expect(item.id == "drv_9")
        #expect(http.recorded.count == 1)
    }

    @Test func cancelAbortsTheUploadAndStopsSending() async throws {
        let file = try scratchFile(content)
        defer { try? FileManager.default.removeItem(at: file) }
        let (started, startedSignal) = AsyncStream.makeStream(of: Void.self)
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let http = server(uploaded: []) { part in
            guard part == 1 else { return }
            startedSignal.yield()
            for await _ in gate { break }
        }
        let uploader = DriveUploader(api: http.client.drive, fileURL: file)
        let running = Task { try await uploader.upload() }

        for await _ in started { break }
        await uploader.cancel()
        open.yield()

        await #expect(throws: CancellationError.self) { try await running.value }
        let calls = http.recorded
        #expect(calls.filter { $0.method == .delete }.map(\.url.path) == ["/api/v1/drive/upload/upl_1"])
        #expect(calls.filter { $0.method == .put }.count == 1)
        #expect(calls.filter { $0.method == .post && $0.url.path.hasSuffix("upl_1") }.isEmpty)
    }

    @Test func failedPartLeavesTheUploadOpenForResume() async throws {
        let file = try scratchFile(content)
        defer { try? FileManager.default.removeItem(at: file) }
        let http = ScriptedHTTP { request in
            switch (request.method, request.url.path) {
            case (.post, "/api/v1/drive/upload"): json(#"{"id":"upl_1","partSize":4,"parts":3,"uploaded":[]}"#)
            default: throw HTTPError.server(status: 500, body: Data(#"{"error":"boom"}"#.utf8))
            }
        }
        let uploader = DriveUploader(api: http.client.drive, fileURL: file)
        let error = await #expect(throws: APIError.self) { try await uploader.upload() }
        #expect(error?.serverMessage == "boom")
        #expect(http.recorded.filter { $0.method == .delete }.isEmpty)
    }

    @Test func fingerprintDependsOnContentSizeAndName() throws {
        let a = try scratchFile(Data("abc".utf8))
        let b = try scratchFile(Data("abd".utf8))
        defer {
            try? FileManager.default.removeItem(at: a)
            try? FileManager.default.removeItem(at: b)
        }
        let first = try DriveUploader.fingerprint(of: a, name: "x")
        #expect(first.count == 64)
        #expect(first == (try DriveUploader.fingerprint(of: a, name: "x")))
        #expect(first != (try DriveUploader.fingerprint(of: b, name: "x")))
        #expect(first != (try DriveUploader.fingerprint(of: a, name: "y")))
    }

    @Test func fingerprintSamplesOnlyTheEndsOfALargeFile() throws {
        let mebibyte = DriveUploader.fingerprintSampleBytes
        var data = Data(repeating: 1, count: mebibyte * 3)
        let file = try scratchFile(data)
        defer { try? FileManager.default.removeItem(at: file) }
        let before = try DriveUploader.fingerprint(of: file, name: "big")
        // The middle is not read.
        data[mebibyte * 3 / 2] = 9
        try data.write(to: file)
        #expect(try DriveUploader.fingerprint(of: file, name: "big") == before)
        // The last byte is.
        data[data.count - 1] = 9
        try data.write(to: file)
        #expect(try DriveUploader.fingerprint(of: file, name: "big") != before)
    }

    @Test func partRequestCarriesRawBytesOnAPutThatMayBeRetried() async throws {
        let http = RecordingHTTP(body: #"{"partNumber":2,"etag":"abc"}"#)
        let client = ServerAPIClient(baseURL: URL(string: "https://drive.test")!, credential: Credential(bearerKey: "k"), http: http)
        let etag = try await client.drive.uploadPart(uploadID: "upl 1", part: 2, data: Data([1, 2, 3]))
        let request = try #require(http.requests.withLock { $0.first })
        #expect(etag == "abc")
        #expect(request.method == .put && request.idempotent && request.body == Data([1, 2, 3]))
        #expect(request.url.absoluteString == "https://drive.test/api/v1/drive/upload/upl%201?part=2")
        #expect(request.headers["Content-Type"] == "application/octet-stream")
    }
}

// MARK: Download

@Suite struct DriveDownloadTests {
    private let content = Data((0..<25).map { UInt8($0) })

    /// Serves `data` with Range and ETag like the route does. `failOn` throws a transport error on that request number (1-based).
    private func server(
        data: Data? = nil, etag: String = #""v1""#, failOn: Int? = nil, ignoreRange: Bool = false
    ) -> ScriptedHTTP {
        let data = data ?? content
        let count = Mutex(0)
        return ScriptedHTTP { request in
            let number = count.withLock { value -> Int in
                value += 1
                return value
            }
            if number == failOn { throw HTTPError.transport(.networkConnectionLost) }
            if data.isEmpty { throw HTTPError.client(status: 416, body: Data()) }
            if ignoreRange { return HTTPResponse(status: 200, headers: ["etag": etag], body: data) }
            let spec = request.headers["Range"] ?? ""
            let bounds = spec.dropFirst("bytes=".count).split(separator: "-").compactMap { Int($0) }
            let start = bounds[0]
            let end = min(bounds[1], data.count - 1)
            return HTTPResponse(
                status: 206, headers: ["etag": etag, "content-range": "bytes \(start)-\(end)/\(data.count)"],
                body: data.subdata(in: start..<(end + 1)))
        }
    }

    private func destination() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("drive-download-\(UUID().uuidString)")
    }

    private func ranges(_ http: ScriptedHTTP) -> [String] {
        http.recorded.compactMap { $0.headers["Range"] }
    }

    @Test func downloadsInRangedChunks() async throws {
        let http = server()
        let file = destination()
        defer { try? FileManager.default.removeItem(at: file) }
        let seen = Mutex<[DriveDownloadProgress]>([])
        let result = try await http.client.drive.download(
            path: ["api", "v1", "drive", "items", "drv_1", "content"], to: file, resumeETag: nil, chunkBytes: 10,
            progress: { event in seen.withLock { $0.append(event) } })

        #expect(try Data(contentsOf: file) == content)
        #expect(result == DriveDownloadResult(bytes: 25, etag: #""v1""#, resumedFrom: 0))
        #expect(ranges(http) == ["bytes=0-9", "bytes=10-19", "bytes=20-29"])
        let events = seen.withLock { $0 }
        #expect(events.map(\.receivedBytes) == [10, 20, 25])
        #expect(events.allSatisfy { $0.totalBytes == 25 && $0.etag == #""v1""# })
        let request = try #require(http.recorded.first)
        #expect(request.url.path == "/api/v1/drive/items/drv_1/content" && request.idempotent)
        #expect(request.headers["Accept"] == "*/*" && request.credential == Credential(bearerKey: "k"))
        #expect(request.maxResponseBytes < HTTPRequest.defaultMaxResponseBytes)
    }

    @Test func resumesAfterTheBytesAlreadyOnDisk() async throws {
        let http = server()
        let file = destination()
        defer { try? FileManager.default.removeItem(at: file) }
        try content.prefix(10).write(to: file)

        let result = try await http.client.drive.download(
            path: ["api", "v1", "drive", "items", "drv_1", "content"], to: file, resumeETag: #""v1""#, chunkBytes: 10, progress: nil)

        #expect(ranges(http) == ["bytes=10-19", "bytes=20-29"])
        #expect(try Data(contentsOf: file) == content)
        #expect(result.resumedFrom == 10 && result.bytes == 25)
    }

    @Test func interruptedDownloadResumesFromTheReportedETag() async throws {
        let file = destination()
        defer { try? FileManager.default.removeItem(at: file) }
        let etag = Mutex<String?>(nil)
        let failing = server(failOn: 2)
        let error = await #expect(throws: APIError.self) {
            try await failing.client.drive.download(
                path: ["x"], to: file, resumeETag: nil, chunkBytes: 10, progress: { event in etag.withLock { $0 = event.etag } })
        }
        #expect(error == .other(.transport(.networkConnectionLost)))
        #expect(try Data(contentsOf: file) == content.prefix(10))

        let healthy = server()
        let result = try await healthy.client.drive.download(
            path: ["x"], to: file, resumeETag: etag.withLock { $0 }, chunkBytes: 10, progress: nil)
        #expect(ranges(healthy) == ["bytes=10-19", "bytes=20-29"])
        #expect(try Data(contentsOf: file) == content)
        #expect(result.resumedFrom == 10)
    }

    @Test func changedFileRestartsFromTheBeginning() async throws {
        let newContent = Data((100..<125).map { UInt8($0) })
        let http = server(data: newContent, etag: #""v2""#)
        let file = destination()
        defer { try? FileManager.default.removeItem(at: file) }
        try content.prefix(10).write(to: file)

        let result = try await http.client.drive.download(
            path: ["x"], to: file, resumeETag: #""v1""#, chunkBytes: 10, progress: nil)

        #expect(ranges(http) == ["bytes=10-19", "bytes=0-9", "bytes=10-19", "bytes=20-29"])
        #expect(try Data(contentsOf: file) == newContent)
        #expect(result == DriveDownloadResult(bytes: 25, etag: #""v2""#, resumedFrom: 0))
    }

    @Test func withoutResumeETagTheDestinationIsReplaced() async throws {
        let http = server()
        let file = destination()
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(repeating: 7, count: 40).write(to: file)
        try await http.client.drive.download(path: ["x"], to: file, resumeETag: nil, chunkBytes: 10, progress: nil)
        #expect(try Data(contentsOf: file) == content)
        #expect(ranges(http).first == "bytes=0-9")
    }

    @Test func serverThatIgnoresRangeReplacesTheFile() async throws {
        let http = server(ignoreRange: true)
        let file = destination()
        defer { try? FileManager.default.removeItem(at: file) }
        try content.prefix(10).write(to: file)
        let result = try await http.client.drive.download(path: ["x"], to: file, resumeETag: #""v1""#, chunkBytes: 100, progress: nil)
        #expect(try Data(contentsOf: file) == content)
        #expect(result.bytes == 25 && result.resumedFrom == 0)
    }

    @Test func emptyFileIsAnEmptyDownload() async throws {
        let http = server(data: Data())
        let file = destination()
        defer { try? FileManager.default.removeItem(at: file) }
        let result = try await http.client.drive.download(path: ["x"], to: file, resumeETag: nil, chunkBytes: 10, progress: nil)
        #expect(result.bytes == 0)
        #expect(try Data(contentsOf: file).isEmpty)
    }

    @Test func rangeThatDoesNotStartWhereAskedIsRejected() async throws {
        let http = ScriptedHTTP { _ in
            HTTPResponse(status: 206, headers: ["content-range": "bytes 5-9/25"], body: Data(count: 5))
        }
        let file = destination()
        defer { try? FileManager.default.removeItem(at: file) }
        await #expect(throws: DriveTransferError.badRange("bytes 5-9/25")) {
            try await http.client.drive.download(path: ["x"], to: file, resumeETag: nil, chunkBytes: 10, progress: nil)
        }
    }

    @Test func notFoundIsReportedAsAPIError() async throws {
        let http = ScriptedHTTP { _ in throw HTTPError.notFound(body: Data(#"{"error":"Not found"}"#.utf8)) }
        let file = destination()
        defer { try? FileManager.default.removeItem(at: file) }
        await #expect(throws: APIError.notFound(message: "Not found")) {
            try await http.client.drive.downloadAttachment(attachmentID: "att_1", to: file)
        }
        #expect(http.recorded.first?.url.path == "/api/v1/drive/attachments/att_1/content")
    }

    @Test func publicEntryPointUsesTheItemContentRoute() async throws {
        let http = server()
        let file = destination()
        defer { try? FileManager.default.removeItem(at: file) }
        try await http.client.drive.download(itemID: "drv 1", to: file)
        #expect(http.recorded.first?.url.path == "/api/v1/drive/items/drv 1/content")
        #expect(http.recorded.first?.url.absoluteString.contains("drv%201") == true)
        #expect(try Data(contentsOf: file) == content)
    }
}
