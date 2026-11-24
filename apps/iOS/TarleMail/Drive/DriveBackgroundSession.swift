import Foundation
import Synchronization
import TMNetworking
import TMServerAPI

/// The background `URLSession` the parts of Drive uploads go through (plans/02 I8.3).
///
/// A part is written to a file first and handed to the system as an upload task from that file. From then on the system
/// sends it, also while the app is suspended or after the app was ended, and wakes the app when the session has events
/// (`application(_:handleEventsForBackgroundURLSession:)`). The next part, and the final call that completes the upload,
/// are sent by the app when it runs again, so a large file moves forward one part per wake-up of the app. What the
/// server holds is the truth: after a restart ``DriveUploader`` asks the server which parts it has, and a part that
/// finished while the app was dead is not sent again.
///
/// One session for the whole app: a task is named by the key of its part (`<upload id>#<part>`), which is unique on the
/// server. The delegate callbacks arrive on the session's own queue, so the state is behind a lock.
final class DriveBackgroundSession: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = DriveBackgroundSession()

    static var identifier: String { (Bundle.main.bundleIdentifier ?? "com.tarle.mail.ios") + ".drive-upload" }

    private struct State {
        var waiters: [Int: CheckedContinuation<Void, any Error>] = [:]
        var bodies: [Int: Data] = [:]
        /// Folders the part files are written to; a finished part's file is removed from all of them.
        var directories: Set<URL> = []
        var eventsHandler: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())
    private var session: URLSession!

    private override init() {
        super.init()
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.sessionSendsLaunchEvents = true
        // The part waits for the network instead of failing; the queue shows it as uploading until it can go.
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForResource = 3 * 24 * 3600
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    // MARK: App delegate

    /// The system relaunched the app for the events of this session. The session exists again (created above), so its
    /// delegate gets what happened; `handler` is called when it has them all, and the system then suspends the app.
    func adopt(identifier: String, handler: @escaping @Sendable () -> Void) -> Bool {
        guard identifier == Self.identifier else { return false }
        state.withLock { $0.eventsHandler = handler }
        return true
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let handler = state.withLock { state -> (@Sendable () -> Void)? in
            defer { state.eventsHandler = nil }
            return state.eventsHandler
        }
        if let handler { DispatchQueue.main.async(execute: handler) }
    }

    // MARK: Sending

    /// Sends one part and returns when the server has answered. A task of the same part that an earlier launch started
    /// and that is still running is joined, not started a second time (and its file is left alone).
    func send(_ data: Data, as transfer: DrivePartTransfer, bearer: String, partsDirectory: URL) async throws {
        state.withLock { _ = $0.directories.insert(partsDirectory) }
        let running = await session.allTasks.first { $0.taskDescription == transfer.key && $0.state != .completed }
        let task: URLSessionTask
        if let running {
            task = running
        } else {
            let file = Self.file(for: transfer.key, in: partsDirectory)
            try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var request = URLRequest(url: transfer.url)
            request.httpMethod = "PUT"
            for (name, value) in transfer.headers { request.setValue(value, forHTTPHeaderField: name) }
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
            task = session.uploadTask(with: request, fromFile: file)
            task.taskDescription = transfer.key
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                state.withLock { $0.waiters[task.taskIdentifier] = continuation }
                if task.state == .suspended { task.resume() }
                // Finished between the lookup and now: the delegate may have run before the waiter was in place.
                if task.state == .completed { resolve(task) }
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// Removes the part files no running task needs: what a crash or a part that finished while the app was dead left
    /// behind. A file younger than a minute is left alone, it may belong to a task that is just being created.
    func removeStrayFiles(in directory: URL) async {
        let live = Set(await session.allTasks.compactMap(\.taskDescription).map(Self.fileName))
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where !live.contains(file.lastPathComponent) {
            let written = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let written, Date.now.timeIntervalSince(written) < 60 { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: Part files

    static func fileName(for key: String) -> String {
        (key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? UUID().uuidString) + ".part"
    }

    private static func file(for key: String, in directory: URL) -> URL {
        directory.appending(path: fileName(for: key))
    }

    // MARK: Delegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        // Only an error answer has a body worth keeping, and a small one.
        state.withLock { state in
            guard state.bodies[dataTask.taskIdentifier, default: Data()].count < HTTPError.maxErrorBodyBytes else { return }
            state.bodies[dataTask.taskIdentifier, default: Data()].append(data)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        resolve(task)
    }

    /// The upload endpoint does not redirect; a redirect would send the key somewhere else.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    /// Ends the wait on `task` with its outcome and removes the part file. Safe to call twice: the second finds no waiter.
    private func resolve(_ task: URLSessionTask) {
        let (continuation, body, directories) = state.withLock { state in
            (state.waiters.removeValue(forKey: task.taskIdentifier), state.bodies.removeValue(forKey: task.taskIdentifier), state.directories)
        }
        if let key = task.taskDescription {
            for directory in directories { try? FileManager.default.removeItem(at: Self.file(for: key, in: directory)) }
        }
        guard let continuation else { return }
        if let error = task.error {
            let code = (error as? URLError)?.code
            continuation.resume(throwing: code == .cancelled ? CancellationError() : APIError.other(.transport(code ?? .unknown)))
        } else if let status = (task.response as? HTTPURLResponse)?.statusCode {
            if (200..<300).contains(status) {
                continuation.resume()
            } else {
                continuation.resume(throwing: APIError.partFailure(status: status, body: body ?? Data()))
            }
        } else {
            continuation.resume(throwing: APIError.other(.transport(.badServerResponse)))
        }
    }
}

/// Sends the parts of one account's uploads through the background session. Built with the account's key; the part
/// files go to `partsDirectory` in the account's folder, which sign-out removes with everything else of the account.
struct BackgroundPartTransport: DriveUploadTransport {
    let bearer: String
    let partsDirectory: URL

    init(bearer: String, partsDirectory: URL) {
        self.bearer = bearer
        self.partsDirectory = partsDirectory
        try? FileManager.default.createDirectory(
            at: partsDirectory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    }

    func send(_ data: Data, as transfer: DrivePartTransfer) async throws {
        try await DriveBackgroundSession.shared.send(data, as: transfer, bearer: bearer, partsDirectory: partsDirectory)
    }
}
