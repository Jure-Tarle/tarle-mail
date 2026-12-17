import Foundation
import TMNetworking

/// `{"@type": "StateChange", "changed": {accountId: {Mailbox: state, Email: state, ...}}}` (RFC 8620 section 7.1).
public struct StateChange: Decodable, Equatable, Sendable {
    public var changed: [String: [String: String]]

    public init(changed: [String: [String: String]]) {
        self.changed = changed
    }

    public func states(for accountId: String) -> [String: String]? {
        changed[accountId]
    }
}

/// Waiting time between connection attempts: doubles after each failure up to `maximum`, starts over after a
/// connection that delivered data.
public struct EventSourceBackoff: Equatable, Sendable {
    public var initial: Duration
    public var maximum: Duration

    public init(initial: Duration = .seconds(1), maximum: Duration = .seconds(60)) {
        self.initial = initial
        self.maximum = maximum
    }

    public static let none = EventSourceBackoff(initial: .zero, maximum: .zero)

    func next(after delay: Duration) -> Duration {
        min(delay * 2, maximum)
    }
}

struct SSEEvent: Equatable {
    var name: String
    var data: String
}

/// Incremental `text/event-stream` parser (WHATWG HTML section 9.2). It reads bytes itself because
/// `URLSession.AsyncBytes.lines` drops the empty lines that end an event.
struct SSEParser {
    private var line: [UInt8] = []
    private var previousWasCR = false
    private var name = ""
    private var data: [String] = []

    mutating func feed(_ bytes: some Sequence<UInt8>) -> [SSEEvent] {
        var events: [SSEEvent] = []
        for byte in bytes {
            switch byte {
            case UInt8(ascii: "\r"):
                if let event = endLine() { events.append(event) }
                previousWasCR = true
            case UInt8(ascii: "\n"):
                if !previousWasCR, let event = endLine() { events.append(event) }
                previousWasCR = false
            default:
                line.append(byte)
                previousWasCR = false
            }
        }
        return events
    }

    private mutating func endLine() -> SSEEvent? {
        defer { line.removeAll(keepingCapacity: true) }
        var text = String(decoding: line, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        if text.isEmpty {
            defer {
                name = ""
                data = []
            }
            return data.isEmpty ? nil : SSEEvent(name: name.isEmpty ? "message" : name, data: data.joined(separator: "\n"))
        }
        if text.hasPrefix(":") { return nil }
        let field: Substring
        var value: Substring
        if let colon = text.firstIndex(of: ":") {
            field = text[..<colon]
            value = text[text.index(after: colon)...]
            if value.hasPrefix(" ") { value = value.dropFirst() }
        } else {
            field = text[...]
            value = ""
        }
        switch field {
        case "event": name = String(value)
        case "data": data.append(String(value))
        default: break
        }
        return nil
    }
}

extension JMAPClient {
    /// Connects to the event source (`eventSourceUrl?types=...&closeafter=no&ping=...`) and yields every state change.
    ///
    /// The stream reconnects with `backoff` when the connection ends or fails, and finishes when the consumer stops
    /// iterating or cancels, or on 401 or 403 (the key is no longer valid) and `insecureTransport`; `onFatalError`
    /// receives that error. A connection that stays silent for three ping intervals is dropped and re-opened.
    /// After a reconnect the server sends the current state first, so a change that happened in between is not lost.
    public nonisolated func stateChanges(
        types: [String] = ["*"], pingSeconds: Int = 30, backoff: EventSourceBackoff = EventSourceBackoff(),
        onFatalError: (@Sendable (JMAPError) -> Void)? = nil
    ) -> AsyncStream<StateChange> {
        AsyncStream { continuation in
            let task = Task {
                var delay = backoff.initial
                while !Task.isCancelled {
                    do {
                        if try await self.streamOnce(types: types, pingSeconds: pingSeconds, into: continuation) {
                            delay = backoff.initial
                        }
                    } catch is CancellationError {
                        break
                    } catch let error as JMAPError where error.endsEventStream {
                        onFatalError?(error)
                        break
                    } catch {
                        // Transient: wait and connect again.
                    }
                    do { try await Task.sleep(for: delay) } catch { break }
                    delay = backoff.next(after: delay)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// One connection. Returns true when it delivered data.
    private func streamOnce(
        types: [String], pingSeconds: Int, into continuation: AsyncStream<StateChange>.Continuation
    ) async throws -> Bool {
        let session = try await session()
        var request = try authorizedGET(
            try session.eventSourceURL(types: types, pingSeconds: pingSeconds), accept: "text/event-stream"
        )
        request.timeoutInterval = TimeInterval(pingSeconds * 3)
        let redirects = RedirectPolicy()
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await transferSession.bytes(for: request, delegate: redirects)
        } catch let error as URLError {
            throw Self.transferError(error, redirects: redirects)
        }
        if redirects.refused { throw JMAPError.http(.invalidRedirect) }
        guard let http = response as? HTTPURLResponse else { throw JMAPError.http(.transport(.badServerResponse)) }
        guard (200..<300).contains(http.statusCode) else {
            throw JMAPError.mapping(Self.httpError(status: http.statusCode, response: http, body: Data()))
        }

        var parser = SSEParser()
        var delivered = false
        do {
            for try await byte in bytes {
                for event in parser.feed(CollectionOfOne(byte)) {
                    delivered = true
                    guard event.name == "state",
                          let change = try? JMAPCoding.decoder().decode(StateChange.self, from: Data(event.data.utf8))
                    else { continue }
                    if case .terminated = continuation.yield(change) { return delivered }
                }
            }
        } catch let error as URLError {
            // A dropped connection is a normal end of this attempt.
            if error.code == .cancelled { throw CancellationError() }
        }
        return delivered
    }
}

extension JMAPError {
    /// Errors a reconnect cannot fix.
    var endsEventStream: Bool {
        switch self {
        case .http(.unauthorized), .http(.forbidden), .http(.insecureTransport), .invalidSession, .missingMailAccount:
            true
        default:
            false
        }
    }
}
