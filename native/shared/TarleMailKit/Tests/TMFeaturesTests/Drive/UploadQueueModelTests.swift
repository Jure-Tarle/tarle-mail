import Foundation
import Testing
import TMNetworking
import TMServerAPI
@testable import TMFeatures

@MainActor
struct UploadQueueModelTests {
    private let start = "\(driveBase)/upload"
    private let part = "\(driveBase)/upload/up1"

    private struct Env {
        var session: AccountSession
        var http: DriveHTTP
        var fake: FakeHTTP
        var directory: URL

        func file(_ name: String, _ content: String = "abcdef") throws -> URL {
            let url = directory.appending(path: name)
            try Data(content.utf8).write(to: url)
            return url
        }

        var queueFile: URL { directory.appending(path: "queue.json") }
    }

    /// A server that takes 4-byte parts: "abcdef" is two parts.
    private func make(uploaded: String = "[]") async throws -> Env {
        let (session, http, fake) = try await driveSession()
        fake.json("POST", start, #"{"id":"up1","partSize":4,"parts":2,"uploaded":\#(uploaded),"resumed":\#(uploaded != "[]")}"#)
        fake.json("PUT", part, #"{"etag":"e1"}"#)
        fake.json("POST", part, #"{"item":\#(entryJSON("new", "abcdef.txt"))}"#)
        fake.json("DELETE", part, "{}")
        return Env(session: session, http: http, fake: fake, directory: try temporaryDirectory())
    }

    private func partNumbers(_ env: Env) -> [String] {
        env.fake.requests("PUT", part).compactMap { queryItems($0)["part"] }
    }

    @Test func uploadsFilesAndMarksThemDone() async throws {
        let env = try await make()
        let queue = UploadQueueModel(session: env.session)
        await queue.enqueue([try env.file("a.txt")], into: "d1")
        await queue.waitUntilIdle()
        #expect(queue.items.map(\.state) == [.done])
        #expect(queue.items[0].sentBytes == 6 && queue.items[0].fraction == 1)
        #expect(partNumbers(env) == ["1", "2"])
        let body = try jsonBody(try #require(env.fake.requests("POST", start).last))
        #expect(body["name"] as? String == "a.txt" && body["parentId"] as? String == "d1" && body["size"] as? Int == 6)
    }

    @Test func runsTwoAtATime() async throws {
        let env = try await make()
        env.http.hangPartUploads(true)
        let queue = UploadQueueModel(session: env.session)
        await queue.enqueue([try env.file("a"), try env.file("b"), try env.file("c")], into: nil)
        #expect(queue.items.map(\.state) == [.uploading, .uploading, .queued])
        queue.pauseAll()
        // Pausing the running ones lets the waiting one start; pausing it too stops everything.
        #expect(queue.items.allSatisfy { $0.state == .paused })
    }

    @Test func pauseKeepsTheUploadOnTheServerAndResumeFinishesIt() async throws {
        let env = try await make()
        env.http.hangPartUploads(true)
        let queue = UploadQueueModel(session: env.session)
        await queue.enqueue([try env.file("a.txt")], into: nil)
        let id = queue.items[0].id
        #expect(try await eventually { env.http.hung > 0 })
        queue.pause(id)
        #expect(queue.items[0].state == .paused)
        #expect(env.fake.requests("DELETE", part).isEmpty)
        env.http.hangPartUploads(false)
        queue.resume(id)
        #expect(queue.items[0].state == .uploading)
        await queue.waitUntilIdle()
        #expect(queue.items[0].state == .done)
        #expect(env.fake.requests("DELETE", part).isEmpty)
    }

    @Test func cancelAbortsTheServerUploadAndDropsTheItem() async throws {
        let env = try await make()
        env.http.hangPartUploads(true)
        let queue = UploadQueueModel(session: env.session)
        await queue.enqueue([try env.file("a.txt")], into: nil)
        #expect(try await eventually { env.http.hung > 0 })
        await queue.cancel(queue.items[0].id)
        #expect(queue.items.isEmpty)
        #expect(env.fake.requests("DELETE", part).count == 1)
    }

    @Test func shutDownStopsTheRunsAndWritesNothingAgain() async throws {
        let env = try await make()
        env.http.hangPartUploads(true)
        let queue = UploadQueueModel(session: env.session, persistenceURL: env.queueFile)
        await queue.enqueue([try env.file("a"), try env.file("b"), try env.file("c")], into: nil)
        #expect(try await eventually { env.http.hung > 0 })
        #expect(FileManager.default.fileExists(atPath: env.queueFile.path))
        try FileManager.default.removeItem(at: env.queueFile)
        let started = env.fake.requests("POST", start).count

        queue.shutDown()
        await queue.enqueue([try env.file("d")], into: nil)
        queue.resumeAll()

        #expect(queue.items.allSatisfy { $0.state != .uploading })
        #expect(!FileManager.default.fileExists(atPath: env.queueFile.path))
        await queue.waitUntilIdle()
        #expect(env.fake.requests("POST", start).count == started)
    }

    @Test func aQueuedItemCanBeCancelledWithoutATrip() async throws {
        let env = try await make()
        env.http.hangPartUploads(true)
        let queue = UploadQueueModel(session: env.session)
        await queue.enqueue([try env.file("a"), try env.file("b"), try env.file("c")], into: nil)
        await queue.cancel(queue.items[2].id)
        #expect(queue.items.count == 2)
        #expect(env.fake.requests("DELETE", part).isEmpty)
        queue.pauseAll()
    }

    @Test func quotaErrorIsSurfacedAndOthersGoOn() async throws {
        let env = try await make()
        env.fake.on("POST", start) { request in
            if try jsonBody(request)["name"] as? String == "big" { throw HTTPError.payloadTooLarge }
            return HTTPResponse(status: 200, body: Data(#"{"id":"up1","partSize":4,"parts":2,"uploaded":[],"resumed":false}"#.utf8))
        }
        let queue = UploadQueueModel(session: env.session)
        await queue.enqueue([try env.file("big"), try env.file("small")], into: nil)
        await queue.waitUntilIdle()
        #expect(queue.items[0].state == .failed(.quotaExceeded))
        #expect(queue.items[1].state == .done)
        #expect(queue.quotaExceeded)
        // Freed space, try again.
        env.fake.json("POST", start, #"{"id":"up1","partSize":4,"parts":2,"uploaded":[],"resumed":false}"#)
        queue.retry(queue.items[0].id)
        await queue.waitUntilIdle()
        #expect(queue.items.allSatisfy { $0.state == .done } && !queue.quotaExceeded)
    }

    @Test func offlineFailureIsNamedAndRetryable() async throws {
        let env = try await make()
        env.fake.fail("POST", start, .transport(.notConnectedToInternet))
        let queue = UploadQueueModel(session: env.session)
        await queue.enqueue([try env.file("a.txt")], into: nil)
        await queue.waitUntilIdle()
        #expect(queue.items[0].state == .failed(.offline))
        env.fake.json("POST", start, #"{"id":"up1","partSize":4,"parts":2,"uploaded":[],"resumed":false}"#)
        queue.retry(queue.items[0].id)
        await queue.waitUntilIdle()
        #expect(queue.items[0].state == .done)
    }

    @Test func aMissingFileFailsWithoutARequest() async throws {
        let env = try await make()
        let queue = UploadQueueModel(session: env.session)
        await queue.enqueue([env.directory.appending(path: "gone.txt")], into: nil)
        await queue.waitUntilIdle()
        #expect(queue.items[0].state == .failed(.fileUnavailable))
        #expect(env.fake.requests("POST", start).isEmpty)
    }

    @Test func aRestartedQueueResumesOnlyTheMissingParts() async throws {
        let env = try await make(uploaded: "[1]")
        env.http.hangPartUploads(true)
        let before = UploadQueueModel(session: env.session, persistenceURL: env.queueFile)
        await before.enqueue([try env.file("a.txt")], into: "d1")
        #expect(before.items[0].state == .uploading)
        #expect(try await eventually { env.http.hung > 0 })

        // The app ends here; the next launch reads the queue file.
        env.http.hangPartUploads(false)
        let after = UploadQueueModel(session: env.session, persistenceURL: env.queueFile)
        #expect(after.items.count == 1 && after.items[0].state == .queued)
        #expect(after.items[0].name == "a.txt" && after.items[0].parentID == "d1" && after.items[0].size == 6)
        #expect(env.fake.requests("PUT", part).isEmpty)
        after.start()
        await after.waitUntilIdle()
        #expect(after.items[0].state == .done)
        #expect(partNumbers(env) == ["2"])
        before.pauseAll()
    }

    @Test func pausedAndFailedItemsSurviveARestartAsTheyAre() async throws {
        let env = try await make()
        env.http.hangPartUploads(true)
        let first = UploadQueueModel(session: env.session, persistenceURL: env.queueFile)
        await first.enqueue([try env.file("a")], into: nil)
        first.pause(first.items[0].id)
        let second = UploadQueueModel(session: env.session, persistenceURL: env.queueFile)
        #expect(second.items.map(\.state) == [.paused])
        second.start()
        #expect(second.items[0].state == .paused)
    }

    private func storedJSON(_ url: URL) throws -> [[String: Any]] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
    }

    @Test func filesInsideTheBaseDirectoryArePersistedRelative() async throws {
        let env = try await make()
        env.http.hangPartUploads(true)
        let queue = UploadQueueModel(session: env.session, persistenceURL: env.queueFile, baseDirectory: env.directory)
        let outside = try temporaryDirectory().appending(path: "o.txt")
        try Data("abcdef".utf8).write(to: outside)
        await queue.enqueue([try env.file("a.txt"), outside], into: nil)
        queue.pauseAll()
        let stored = try storedJSON(env.queueFile)
        #expect(stored[0]["relativePath"] as? String == "a.txt" && stored[0]["fileURL"] == nil)
        #expect(stored[1]["relativePath"] == nil && stored[1]["fileURL"] != nil)

        // The container moves: the same queue file, the files under another base.
        let moved = try temporaryDirectory()
        try FileManager.default.copyItem(at: env.directory.appending(path: "a.txt"), to: moved.appending(path: "a.txt"))
        let after = UploadQueueModel(session: env.session, persistenceURL: env.queueFile, baseDirectory: moved)
        #expect(after.items[0].fileURL.standardizedFileURL == moved.appending(path: "a.txt").standardizedFileURL)
        #expect(after.items[1].fileURL.standardizedFileURL == outside.standardizedFileURL)
    }

    @Test func anOlderQueueWithAbsolutePathsIsMigrated() async throws {
        let env = try await make()
        let base = try temporaryDirectory()
        let folder = base.appending(path: "DriveUploadFiles/x", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("abcdef".utf8).write(to: folder.appending(path: "a.txt"))
        // The old container path no longer exists; the trailing part still does under the new base.
        let legacy = """
            [{"id":"\(UUID().uuidString)","fileURL":"file:///var/old/Container/Library/DriveUploadFiles/x/a.txt",\
            "name":"a.txt","size":6,"parentID":null,"state":{"paused":{}},"sentBytes":0}]
            """
        try Data(legacy.utf8).write(to: env.queueFile)
        let queue = UploadQueueModel(session: env.session, persistenceURL: env.queueFile, baseDirectory: base)
        #expect(queue.items.count == 1)
        #expect(queue.items[0].fileURL.standardizedFileURL == folder.appending(path: "a.txt").standardizedFileURL)
        let stored = try storedJSON(env.queueFile)
        #expect(stored[0]["relativePath"] as? String == "DriveUploadFiles/x/a.txt" && stored[0]["fileURL"] == nil)
    }

    @Test func anOlderQueueIsReadAsItWasWithoutABaseDirectory() async throws {
        let env = try await make()
        let file = try env.file("a.txt")
        let legacy = """
            [{"id":"\(UUID().uuidString)","fileURL":"\(file.absoluteString)",\
            "name":"a.txt","size":6,"parentID":"d1","state":{"queued":{}},"sentBytes":0}]
            """
        try Data(legacy.utf8).write(to: env.queueFile)
        let queue = UploadQueueModel(session: env.session, persistenceURL: env.queueFile)
        #expect(queue.items.map(\.fileURL) == [file] && queue.items[0].parentID == "d1")
    }

    @Test func finishedItemsAreNotKept() async throws {
        let env = try await make()
        let queue = UploadQueueModel(session: env.session, persistenceURL: env.queueFile)
        await queue.enqueue([try env.file("a")], into: nil)
        await queue.waitUntilIdle()
        #expect(UploadQueueModel(session: env.session, persistenceURL: env.queueFile).items.isEmpty)
        queue.clearFinished()
        #expect(queue.items.isEmpty)
    }

    @Test func foldersAreCreatedAndTheirFilesQueuedInsideThem() async throws {
        let env = try await make()
        let created = Counter()
        env.fake.on("POST", "\(driveBase)/items") { _ in
            created.increment()
            return HTTPResponse(
                status: 200, body: Data(#"{"item":\#(entryJSON("fold\(created.value)", "x", kind: "folder"))}"#.utf8))
        }
        let folder = env.directory.appending(path: "Photos")
        try FileManager.default.createDirectory(at: folder.appending(path: "2026"), withIntermediateDirectories: true)
        try Data("abcdef".utf8).write(to: folder.appending(path: "a.txt"))
        try Data("abcdef".utf8).write(to: folder.appending(path: "2026/b.txt"))
        try Data("x".utf8).write(to: folder.appending(path: ".DS_Store"))

        let queue = UploadQueueModel(session: env.session)
        await queue.enqueue([folder], into: "root")
        await queue.waitUntilIdle()

        let folderBodies = try env.fake.requests("POST", "\(driveBase)/items").map(jsonBody)
        #expect(folderBodies.map { $0["name"] as? String } == ["Photos", "2026"])
        #expect(folderBodies.map { $0["parentId"] as? String } == ["root", "fold1"])
        // The folders are walked by name: "2026" comes before "a.txt".
        #expect(queue.items.map(\.name) == ["b.txt", "a.txt"])
        #expect(queue.items.map(\.parentID) == ["fold2", "fold1"])
        #expect(queue.items.allSatisfy { $0.state == .done })
    }

    @Test func aFolderThatCannotBeCreatedIsReported() async throws {
        let env = try await make()
        env.fake.fail("POST", "\(driveBase)/items", .forbidden(body: Data()))
        let folder = env.directory.appending(path: "Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let queue = UploadQueueModel(session: env.session)
        await queue.enqueue([folder], into: nil)
        #expect(queue.items.isEmpty && queue.lastError == .forbidden)
    }

    @Test func aFinishedUploadRefreshesTheBrowser() async throws {
        let env = try await make()
        env.fake.json("GET", "\(driveBase)/items", listingJSON([]))
        let browser = DriveBrowserModel(session: env.session, sleep: { _ in })
        let queue = UploadQueueModel(session: env.session)
        browser.follow(queue)
        await browser.reload()
        let loads = env.fake.requests("GET", "\(driveBase)/items").count
        await queue.enqueue([try env.file("a.txt")], into: nil)
        await queue.waitUntilIdle()
        #expect(try await eventually { env.fake.requests("GET", "\(driveBase)/items").count > loads })
        browser.stopFollowing()
    }
}
