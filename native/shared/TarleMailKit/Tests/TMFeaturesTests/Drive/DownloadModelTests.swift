import Foundation
import Testing
import TMNetworking
import TMServerAPI
@testable import TMFeatures

@MainActor
struct DownloadModelTests {
    private let content = "/api/v1/drive/items/f1/content"
    private let body = Data("hello world".utf8)

    /// Serves `body` by the `Range` header, with ETag `"v1"`.
    private func serve(_ http: FakeHTTP, path: String, etag: String = "\"v1\"") {
        let body = body
        http.on("GET", path) { request in
            let range = request.headers["Range"] ?? "bytes=0-"
            let start = Int(range.dropFirst("bytes=".count).split(separator: "-").first ?? "0") ?? 0
            let slice = body.dropFirst(start)
            return HTTPResponse(
                status: 206,
                headers: ["ETag": etag, "Content-Range": "bytes \(start)-\(body.count - 1)/\(body.count)"],
                body: Data(slice))
        }
    }

    private func entry(_ id: String = "f1", attachment: Bool = false) throws -> DriveEntry {
        try decodeEntry(entryJSON(id, "hello.txt", size: 11, role: attachment ? "view" : "owner", attachment: attachment))
    }

    @Test func downloadsAFileWithProgress() async throws {
        let (session, _, http) = try await driveSession()
        serve(http, path: content)
        let destination = try temporaryDirectory().appending(path: "hello.txt")
        let model = DownloadModel(session: session)
        let id = model.download(try entry(), to: destination)
        #expect(model.transfers[0].state == .downloading && model.transfers[0].totalBytes == 11)
        await model.waitUntilIdle()
        let transfer = try #require(model.transfers.first { $0.id == id })
        #expect(transfer.state == .done && transfer.fraction == 1 && transfer.etag == "\"v1\"")
        #expect(try Data(contentsOf: destination) == body)
        let query = queryItems(try #require(http.requests("GET", content).last))
        #expect(query["download"] == "1")
    }

    @Test func attachmentsUseTheAttachmentRoute() async throws {
        let (session, _, http) = try await driveSession()
        let path = "/api/v1/drive/attachments/at1/content"
        serve(http, path: path)
        let destination = try temporaryDirectory().appending(path: "scan.png")
        let model = DownloadModel(session: session)
        model.download(try entry("at1", attachment: true), to: destination)
        await model.waitUntilIdle()
        #expect(model.transfers[0].state == .done)
        #expect(http.requests("GET", path).count == 1)
    }

    @Test func resumesAfterTheBytesOnDiskWhenTheETagMatches() async throws {
        let (session, _, http) = try await driveSession()
        serve(http, path: content)
        let destination = try temporaryDirectory().appending(path: "hello.txt")
        try Data("hello".utf8).write(to: destination)
        let model = DownloadModel(session: session)
        model.download(try entry(), to: destination, resumeETag: "\"v1\"")
        await model.waitUntilIdle()
        #expect(model.transfers[0].state == .done)
        #expect(try Data(contentsOf: destination) == body)
        let range = try #require(http.requests("GET", content).first?.headers["Range"])
        #expect(range.hasPrefix("bytes=5-"))
    }

    @Test func aChangedFileRestartsFromTheStart() async throws {
        let (session, _, http) = try await driveSession()
        serve(http, path: content, etag: "\"v2\"")
        let destination = try temporaryDirectory().appending(path: "hello.txt")
        try Data("stale".utf8).write(to: destination)
        let model = DownloadModel(session: session)
        model.download(try entry(), to: destination, resumeETag: "\"v1\"")
        await model.waitUntilIdle()
        #expect(model.transfers[0].state == .done)
        #expect(try Data(contentsOf: destination) == body)
    }

    @Test func aFailedTransferKeepsItsPartAndResumes() async throws {
        let (session, _, http) = try await driveSession()
        http.fail("GET", content, .transport(.notConnectedToInternet))
        let destination = try temporaryDirectory().appending(path: "hello.txt")
        let model = DownloadModel(session: session)
        let id = model.download(try entry(), to: destination)
        await model.waitUntilIdle()
        #expect(model.transfers[0].state == .failed(.offline))
        serve(http, path: content)
        model.resume(id)
        #expect(model.transfers[0].state == .downloading)
        await model.waitUntilIdle()
        #expect(model.transfers[0].state == .done)
        #expect(try Data(contentsOf: destination) == body)
    }

    @Test func cancelDeletesThePartialFileAndTheTransfer() async throws {
        let (session, _, http) = try await driveSession()
        http.fail("GET", content, .server(status: 500, body: Data()))
        let destination = try temporaryDirectory().appending(path: "hello.txt")
        try Data("hel".utf8).write(to: destination)
        let model = DownloadModel(session: session)
        let id = model.download(try entry(), to: destination, resumeETag: "\"v1\"")
        await model.waitUntilIdle()
        guard case .failed = model.transfers[0].state else {
            Issue.record("expected a failed transfer")
            return
        }
        model.cancel(id)
        #expect(model.transfers.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func aFinishedFileSurvivesCancelAndClearFinishedDropsIt() async throws {
        let (session, _, http) = try await driveSession()
        serve(http, path: content)
        let destination = try temporaryDirectory().appending(path: "hello.txt")
        let model = DownloadModel(session: session)
        let id = model.download(try entry(), to: destination)
        await model.waitUntilIdle()
        model.cancel(id)
        #expect(FileManager.default.fileExists(atPath: destination.path))
        model.download(try entry(), to: destination)
        await model.waitUntilIdle()
        model.clearFinished()
        #expect(model.transfers.isEmpty)
    }

    @Test func fetchReturnsTheFileWhenTheTransferIsDone() async throws {
        let (session, _, http) = try await driveSession()
        serve(http, path: content)
        let destination = try temporaryDirectory().appending(path: "hello.txt")
        let model = DownloadModel(session: session)
        let file = try await model.fetch(try entry(), to: destination)
        #expect(file == destination)
        #expect(try Data(contentsOf: file) == body)
        #expect(model.transfers.map(\.state) == [.done])
    }

    @Test func fetchThrowsTheFailureAndKeepsTheTransferForResume() async throws {
        let (session, _, http) = try await driveSession()
        http.fail("GET", content, .transport(.notConnectedToInternet))
        let destination = try temporaryDirectory().appending(path: "hello.txt")
        let model = DownloadModel(session: session)
        await #expect(throws: LoadFailure.offline) {
            try await model.fetch(try entry(), to: destination)
        }
        #expect(model.transfers.map(\.state) == [.failed(.offline)])
    }

    @Test func fetchEndsWithCancellationWhenTheTransferIsCancelled() async throws {
        let (session, _, http) = try await driveSession()
        http.fail("GET", content, .transport(.notConnectedToInternet))
        let destination = try temporaryDirectory().appending(path: "hello.txt")
        let model = DownloadModel(session: session)
        let item = try entry()
        let call = Task { try await model.fetch(item, to: destination) }
        await Task.yield()
        let id = try #require(model.transfers.first).id
        // A paused transfer keeps the call waiting; cancelling it ends the call.
        model.pause(id)
        await Task.yield()
        model.cancel(id)
        await #expect(throws: CancellationError.self) { try await call.value }
        #expect(model.transfers.isEmpty)
    }

    @Test func cancellingTheCallingTaskRemovesTheTransfer() async throws {
        let (session, _, http) = try await driveSession()
        http.fail("GET", content, .transport(.notConnectedToInternet))
        let destination = try temporaryDirectory().appending(path: "hello.txt")
        let model = DownloadModel(session: session)
        let item = try entry()
        let call = Task { try await model.fetch(item, to: destination) }
        call.cancel()
        await #expect(throws: CancellationError.self) { try await call.value }
        await model.waitUntilIdle()
        #expect(model.transfers.isEmpty)
    }
}
