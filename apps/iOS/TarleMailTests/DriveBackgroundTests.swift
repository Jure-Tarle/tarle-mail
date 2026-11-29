import Foundation
import Network
import Synchronization
import Testing
import TMNetworking
import TMServerAPI
@testable import TarleMail

/// The background `URLSession` of Drive uploads (plans/02 I8.3), against a loopback server. This covers what the
/// simulator can show: the part leaves the app as an upload task from a file, carries the key, comes back as success or
/// as the same errors the API client would raise, and its file is gone afterwards. It cannot show the system sending
/// while the app is suspended or ended, or relaunching the app for the session's events; that needs a device.
@Suite("Drive background session", .serialized)
@MainActor
struct DriveBackgroundTests {
    /// A minimal HTTP/1.1 server on the loopback interface. It answers by the `part` query: 1 takes the part, 2 is 413,
    /// 3 is 401. It records what it received.
    private final class LoopbackServer: @unchecked Sendable {
        struct Received: Sendable {
            var method = ""
            var target = ""
            var authorization: String?
            var body = Data()
        }

        private let listener: NWListener
        private let received = Mutex([Received]())
        private let queue = DispatchQueue(label: "tm.tests.loopback")

        var requests: [Received] { received.withLock { $0 } }
        private(set) var port: UInt16 = 0

        init() async throws {
            listener = try NWListener(using: .tcp, on: .any)
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let once = Mutex(false)
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if once.withLock({ let was = $0; $0 = true; return !was }) { continuation.resume() }
                    case .failed(let error):
                        if once.withLock({ let was = $0; $0 = true; return !was }) { continuation.resume(throwing: error) }
                    default:
                        break
                    }
                }
                listener.start(queue: queue)
            }
            port = listener.port?.rawValue ?? 0
        }

        func stop() { listener.cancel() }

        private func accept(_ connection: NWConnection) {
            connection.start(queue: queue)
            read(connection, buffer: Data())
        }

        private func read(_ connection: NWConnection, buffer: Data) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
                guard let self else { return }
                var buffer = buffer
                if let data { buffer.append(data) }
                if let request = Self.parse(buffer) {
                    self.respond(to: request, on: connection)
                } else if error == nil, !isComplete {
                    self.read(connection, buffer: buffer)
                } else {
                    connection.cancel()
                }
            }
        }

        /// Nil until the headers and the whole body (by `Content-Length`) are in.
        private static func parse(_ data: Data) -> Received? {
            guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
            let head = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let start = head[0].split(separator: " ")
            guard start.count >= 2 else { return nil }
            var headers: [String: String] = [:]
            for line in head.dropFirst() {
                if let colon = line.firstIndex(of: ":") {
                    headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
            }
            let length = Int(headers["content-length"] ?? "") ?? 0
            let body = data[end.upperBound...]
            guard body.count >= length else { return nil }
            return Received(method: String(start[0]), target: String(start[1]), authorization: headers["authorization"], body: Data(body.prefix(length)))
        }

        private func respond(to request: Received, on connection: NWConnection) {
            received.withLock { $0.append(request) }
            let part = URLComponents(string: "http://x" + request.target)?.queryItems?.first { $0.name == "part" }?.value
            let (status, text, body): (Int, String, String) = switch part {
            case "2": (413, "Payload Too Large", #"{"error":"quota"}"#)
            case "3": (401, "Unauthorized", #"{"error":"Key revoked"}"#)
            default: (200, "OK", #"{"etag":"e1"}"#)
            }
            let head = "HTTP/1.1 \(status) \(text)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private func transfer(_ server: LoopbackServer, part: Int) -> DrivePartTransfer {
        DrivePartTransfer(
            uploadID: "up-\(UUID().uuidString.prefix(8))", part: part,
            url: URL(string: "http://127.0.0.1:\(server.port)/api/v1/drive/upload/up1?part=\(part)")!,
            headers: ["Content-Type": "application/octet-stream"])
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "tm-bgparts-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aPartIsSentFromAFileWithTheKeyAndItsFileIsRemovedAfterwards() async throws {
        let server = try await LoopbackServer()
        defer { server.stop() }
        let parts = try folder()
        let transport = BackgroundPartTransport(account: "acct-test", bearer: "ep_test_key", partsDirectory: parts)
        try await transport.send(Data("abcd".utf8), as: transfer(server, part: 1))

        let request = try #require(server.requests.first)
        #expect(request.method == "PUT" && request.body == Data("abcd".utf8))
        #expect(request.authorization == "Bearer ep_test_key")
        #expect(request.target.hasPrefix("/api/v1/drive/upload/up1"))
        #expect(await eventually { ((try? FileManager.default.contentsOfDirectory(atPath: parts.path)) ?? ["x"]).isEmpty })
    }

    @Test func errorAnswersBecomeTheErrorsOfTheApiClient() async throws {
        let server = try await LoopbackServer()
        defer { server.stop() }
        let transport = BackgroundPartTransport(account: "acct-test", bearer: "ep_test_key", partsDirectory: try folder())
        await #expect(throws: APIError.other(.payloadTooLarge)) {
            try await transport.send(Data("abcd".utf8), as: transfer(server, part: 2))
        }
        await #expect(throws: APIError.unauthorized(message: "Key revoked")) {
            try await transport.send(Data("abcd".utf8), as: transfer(server, part: 3))
        }
    }

    @Test func cancellingTheTaskCancelsTheTransfer() async throws {
        let parts = try folder()
        let transport = BackgroundPartTransport(account: "acct-test", bearer: "k", partsDirectory: parts)
        // Nothing listens on this port: the transfer waits for the connection until it is cancelled.
        let unreachable = DrivePartTransfer(
            uploadID: "up-\(UUID().uuidString.prefix(8))", part: 1, url: URL(string: "http://127.0.0.1:9/x?part=1")!, headers: [:])
        let task = Task { try await transport.send(Data("abcd".utf8), as: unreachable) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
        #expect(await eventually { ((try? FileManager.default.contentsOfDirectory(atPath: parts.path)) ?? ["x"]).isEmpty })
    }

    @Test func partFilesHaveOneNamePerPartAndNothingElse() {
        #expect(DriveBackgroundSession.fileName(for: "up1#2") == "up1%232.part")
        #expect(DriveBackgroundSession.fileName(for: "up1#2") != DriveBackgroundSession.fileName(for: "up1#3"))
        #expect(!DriveBackgroundSession.fileName(for: "../up#1").contains("/"))
    }

    @Test func taskNamesCarryTheAccountAndNoSecret() {
        let name = DriveBackgroundSession.description(account: "acct|ada/1", key: "up1#2")
        #expect(name.hasSuffix("|up1#2") && !name.dropLast(6).contains("|") && !name.contains("/"))
    }

    @Test func signOutSelectsExactlyTheTasksOfThatAccount() {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        func task(_ description: String?) -> URLSessionTask {
            let task = session.dataTask(with: URL(string: "http://127.0.0.1:9/x")!)
            task.taskDescription = description
            return task
        }
        let mine = [task(DriveBackgroundSession.description(account: "acct-ada", key: "up1#1")), task(DriveBackgroundSession.description(account: "acct-ada", key: "up2#1"))]
        // Another account whose id starts like this one, one with the same key, and tasks without a usable name.
        let others = [
            task(DriveBackgroundSession.description(account: "acct-adam", key: "up3#1")),
            task(DriveBackgroundSession.description(account: "acct-bob", key: "up1#1")),
            task("up1#1"), task(nil),
        ]
        let selected = DriveBackgroundSession.tasks(ofAccount: "acct-ada", in: mine + others)
        #expect(selected.count == 2 && selected.allSatisfy { task in mine.contains { $0 === task } })
    }

    @Test func signOutCancelsThePartUploadsOfThatAccountAndLeavesTheOthers() async throws {
        let parts = try folder()
        let ada = BackgroundPartTransport(account: "acct-ada-cancel", bearer: "k", partsDirectory: parts)
        let bob = BackgroundPartTransport(account: "acct-bob-cancel", bearer: "k", partsDirectory: parts)
        func unreachable() -> DrivePartTransfer {
            DrivePartTransfer(
                uploadID: "up-\(UUID().uuidString.prefix(8))", part: 1, url: URL(string: "http://127.0.0.1:9/x?part=1")!, headers: [:])
        }
        let bobEnded = Mutex(false)
        let adas = Task { try await ada.send(Data("abcd".utf8), as: unreachable()) }
        let bobs = Task {
            defer { bobEnded.withLock { $0 = true } }
            try await bob.send(Data("abcd".utf8), as: unreachable())
        }
        try await Task.sleep(for: .milliseconds(300))
        await DriveBackgroundSession.shared.cancelTasks(ofAccount: "acct-ada-cancel")
        await #expect(throws: (any Error).self) { try await adas.value }
        // The other account's task is still waiting for its connection.
        try await Task.sleep(for: .milliseconds(300))
        #expect(!bobEnded.withLock { $0 })
        bobs.cancel()
        _ = try? await bobs.value
    }

    @Test func onlyTheSessionOfDriveUploadsIsAdopted() {
        let session = DriveBackgroundSession.shared
        let other = session.adopt(identifier: "com.example.other", handler: {})
        let own = session.adopt(identifier: DriveBackgroundSession.identifier, handler: {})
        #expect(!other && own)
    }
}
