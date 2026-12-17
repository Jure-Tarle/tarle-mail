import Foundation
import Synchronization
import Testing
import TMNetworking
import TMServerAPI
@testable import TMFeatures

/// The upload queue with a transport of its own (the app's background `URLSession`): which parts it hands over, what it
/// does with a part that finished while the app was not running, and how a transport failure shows in the queue.
@MainActor
struct UploadTransportTests {
    private let start = "\(driveBase)/upload"
    private let part = "\(driveBase)/upload/up1"

    /// Records the parts it is given and the key it was built with; `failure` makes every part fail.
    private final class RecordingTransport: DriveUploadTransport, Sendable {
        private let state = Mutex((parts: [Int](), keys: [String](), failure: (any Error)?.none, hangs: false, hung: 0))

        var parts: [Int] { state.withLock { $0.parts } }
        var keys: [String] { state.withLock { $0.keys } }
        var hung: Int { state.withLock { $0.hung } }
        func fail(with error: (any Error)?) { state.withLock { $0.failure = error } }
        /// Holds every part until the task is cancelled: the part is "in the hands of the system".
        func hold(_ hangs: Bool) { state.withLock { $0.hangs = hangs } }

        func send(_ data: Data, as transfer: DrivePartTransfer) async throws {
            let hang = state.withLock { state -> Bool in
                if state.hangs { state.hung += 1 }
                return state.hangs
            }
            if hang { try await Task.sleep(for: .seconds(3600)) }
            try state.withLock { state in
                if let failure = state.failure { throw failure }
                state.parts.append(transfer.part)
                state.keys.append(transfer.key)
            }
        }
    }

    private final class Credentials: Sendable {
        let keys = Mutex([String]())
    }

    private struct Env {
        var session: AccountSession
        var fake: FakeHTTP
        var directory: URL
        var transport = RecordingTransport()
        let credentials = Credentials()

        var queueFile: URL { directory.appending(path: "queue.json") }

        func file(_ name: String, _ content: String = "abcdef") throws -> URL {
            let url = directory.appending(path: name)
            try Data(content.utf8).write(to: url)
            return url
        }

        @MainActor func queue(persisted: Bool = false) -> UploadQueueModel {
            UploadQueueModel(
                session: session, persistenceURL: persisted ? queueFile : nil,
                transport: { [transport, credentials] credential in
                    credentials.keys.withLock { $0.append(credential.bearerKey) }
                    return transport
                })
        }
    }

    /// A server with 4-byte parts: "abcdef" is two parts. `uploaded` are the parts it already holds.
    private func make(uploaded: String = "[]") async throws -> Env {
        let (session, _, fake) = try await driveSession()
        fake.json("POST", start, #"{"id":"up1","partSize":4,"parts":2,"uploaded":\#(uploaded),"resumed":\#(uploaded != "[]")}"#)
        fake.json("POST", part, #"{"item":\#(entryJSON("new", "abcdef.txt"))}"#)
        fake.json("DELETE", part, "{}")
        return Env(session: session, fake: fake, directory: try temporaryDirectory())
    }

    @Test func partsGoThroughTheTransportAndNotThroughTheApiClient() async throws {
        let env = try await make()
        let queue = env.queue()
        await queue.enqueue([try env.file("a.txt")], into: nil)
        await queue.waitUntilIdle()
        #expect(queue.items.map(\.state) == [.done])
        #expect(env.transport.parts == [1, 2])
        #expect(env.transport.keys == ["up1#1", "up1#2"])
        #expect(env.fake.requests("PUT", part).isEmpty)
        // The transport is built with the account's key, so it can sign the request itself.
        #expect(env.credentials.keys.withLock { $0 } == ["ep_test_key"])
    }

    @Test func aPartThatFinishedWhileTheAppWasDeadIsNotSentAgain() async throws {
        let env = try await make()
        // Launch 1: the upload starts and part 1 is in the hands of the system; the app ends there.
        env.transport.hold(true)
        let first = env.queue(persisted: true)
        await first.enqueue([try env.file("a.txt")], into: "d1")
        #expect(try await eventually { env.transport.hung > 0 })
        #expect(first.items[0].state == .uploading)

        // The system sends part 1 while nothing of the app runs; the server now holds it.
        env.transport.hold(false)
        env.fake.json("POST", start, #"{"id":"up1","partSize":4,"parts":2,"uploaded":[1],"resumed":true}"#)

        // Launch 2: the queue file is read, the item runs again, and only part 2 is handed over.
        let second = env.queue(persisted: true)
        #expect(second.items.count == 1 && second.items[0].state == .queued && second.items[0].parentID == "d1")
        second.start()
        await second.waitUntilIdle()
        #expect(second.items.map(\.state) == [.done])
        #expect(env.transport.parts == [2])
        #expect(env.fake.requests("POST", part).count == 1)
        first.pauseAll()
    }

    @Test func whenEveryPartFinishedWhileTheAppWasDeadTheUploadIsCompleted() async throws {
        let env = try await make(uploaded: "[1,2]")
        let queue = env.queue(persisted: true)
        await queue.enqueue([try env.file("a.txt")], into: nil)
        await queue.waitUntilIdle()
        #expect(queue.items.map(\.state) == [.done])
        #expect(env.transport.parts.isEmpty)
        #expect(env.fake.requests("POST", part).count == 1)
    }

    @Test func aTransportFailureStopsTheItemAndRetrySendsTheMissingPartsOnly() async throws {
        let env = try await make()
        let queue = env.queue()
        env.transport.fail(with: APIError.other(.payloadTooLarge))
        await queue.enqueue([try env.file("a.txt")], into: nil)
        await queue.waitUntilIdle()
        #expect(queue.items[0].state == .failed(.quotaExceeded))
        #expect(env.fake.requests("DELETE", part).isEmpty)

        env.transport.fail(with: nil)
        env.fake.json("POST", start, #"{"id":"up1","partSize":4,"parts":2,"uploaded":[1],"resumed":true}"#)
        queue.retry(queue.items[0].id)
        await queue.waitUntilIdle()
        #expect(queue.items[0].state == .done)
        #expect(env.transport.parts == [2])
    }

    @Test func thePartRequestCarriesTheUrlAndHeadersOfTheApiCall() async throws {
        let env = try await make()
        let transfer = env.session.services.api.drive.partTransfer(uploadID: "up1", part: 3)
        #expect(transfer.url.absoluteString == "https://mail.example.test/api/v1/drive/upload/up1?part=3")
        #expect(transfer.headers["Content-Type"] == "application/octet-stream")
        #expect(transfer.key == "up1#3")
    }

    @Test func aResponseStatusMapsLikeTheApiClientDoes() {
        #expect(APIError.partFailure(status: 401, body: Data(#"{"error":"Key revoked"}"#.utf8)) == .unauthorized(message: "Key revoked"))
        #expect(APIError.partFailure(status: 403, body: Data()) == .forbidden(message: nil))
        #expect(APIError.partFailure(status: 413, body: Data()) == .other(.payloadTooLarge))
        #expect(APIError.partFailure(status: 409, body: Data()) == .conflict(message: nil, code: nil))
        #expect(APIError.partFailure(status: 503, body: Data()) == .other(.server(status: 503, body: Data())))
    }
}
