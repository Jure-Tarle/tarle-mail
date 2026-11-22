import Foundation
import Synchronization
import Testing
import TMModel
@testable import TMJMAP

private func parse(_ chunks: [String]) -> [SSEEvent] {
    var parser = SSEParser()
    return chunks.flatMap { parser.feed(Data($0.utf8)) }
}

/// AC5: the event stream parser and the reconnecting client.
@Suite struct EventSourceParserTests {
    @Test func stateAndPingEventsAsTheServerWritesThem() {
        let events = parse([
            "event: ping\ndata: {\"interval\": 30}\n\n",
            #"event: state\#ndata: {"@type":"StateChange","changed":{"usr_1":{"Mailbox":"c1:5:ab","Email":"c1:5:ab","Thread":"c1:5:ab"}}}"# + "\n\n",
        ])
        #expect(events.map(\.name) == ["ping", "state"])
        #expect(events[0].data == #"{"interval": 30}"#)
        let change = try? JMAPCoding.decoder().decode(StateChange.self, from: Data(events[1].data.utf8))
        #expect(change?.states(for: "usr_1") == ["Mailbox": "c1:5:ab", "Email": "c1:5:ab", "Thread": "c1:5:ab"])
    }

    @Test func multiLineDataIsJoinedWithNewlines() {
        let events = parse(["event: state\ndata: {\"a\":\ndata: 1}\n\n"])
        #expect(events == [SSEEvent(name: "state", data: "{\"a\":\n1}")])
    }

    @Test func eventsSplitAcrossChunksAndLineEndings() {
        // CRLF, a CR alone, a split inside a field, a split between CR and LF, comments and a missing space.
        let events = parse([
            "event: sta", "te\r\ndata:one\r", "\n\r\n", ": comment\n", "data: two\rdata: three\r\r", "data: \n\n",
        ])
        #expect(events == [SSEEvent(name: "state", data: "one"), SSEEvent(name: "message", data: "two\nthree"), SSEEvent(name: "message", data: "")])
    }

    @Test func eventWithoutDataIsNotDispatchedAndNameResets() {
        let events = parse(["event: state\n\n", "data: x\n\n", "id: 7\nretry: 100\nunknown: y\ndata: z\n\n"])
        #expect(events == [SSEEvent(name: "message", data: "x"), SSEEvent(name: "message", data: "z")])
    }

    @Test func incompleteEventAtTheEndIsDropped() {
        #expect(parse(["event: state\ndata: {\"a\":1}\n"]).isEmpty)
    }

    @Test func fieldWithoutColonAndByteOrderMark() {
        let events = parse(["\u{FEFF}data\n\n", "data: ä\n\n"])
        #expect(events == [SSEEvent(name: "message", data: ""), SSEEvent(name: "message", data: "ä")])
    }
}

@Suite struct EventSourceClientTests {
    private static func state(_ value: String) -> Data {
        Data(#"event: state\#ndata: {"@type":"StateChange","changed":{"usr_1":{"Mailbox":"\#(value)","Email":"\#(value)","Thread":"\#(value)"}}}\#n\#n"#.utf8)
    }

    private static let ping = Data("event: ping\ndata: {\"interval\": 30}\n\n".utf8)

    private func next(_ iterator: inout AsyncStream<StateChange>.Iterator) async -> StateChange? {
        await iterator.next()
    }

    @Test func requestUsesTheSessionTemplateAndBearerKey() async throws {
        let fake = FakeJMAPServer(extraRoutes: { request in
            request.url.path == "/jmap/eventsource" ? .stream(chunks: [Self.state("s1")]) : nil
        })
        let client = fake.client()
        var iterator = client.stateChanges(backoff: .none).makeAsyncIterator()
        let change = await iterator.next()
        #expect(change?.states(for: "usr_1")?["Email"] == "s1")

        let stream = try #require(fake.requests.first { $0.url.path == "/jmap/eventsource" })
        #expect(stream.url.query == "types=*&closeafter=no&ping=30")
        #expect(stream.headers["Authorization"] == "Bearer key-1")
        #expect(stream.headers["Accept"] == "text/event-stream")
    }

    @Test func reconnectsWithBackoffAfterTheConnectionEnds() async throws {
        let connections = Counter(0)
        let fake = FakeJMAPServer(extraRoutes: { request in
            guard request.url.path == "/jmap/eventsource" else { return nil }
            switch connections.next() {
            case 1: return .stream(chunks: [Self.ping, Self.state("s1")])
            case 2: return .failure(.networkConnectionLost)
            case 3: return .response(status: 503)
            default: return .stream(chunks: [Self.state("s2"), Self.ping, Self.state("s3")])
            }
        })
        let stream = fake.client().stateChanges(backoff: .none)
        var seen: [String] = []
        for await change in stream {
            seen.append(change.states(for: "usr_1")?["Email"] ?? "?")
            if seen.count == 3 { break }
        }
        #expect(seen == ["s1", "s2", "s3"])
        #expect(connections.next() >= 5)
    }

    @Test func unauthorizedEndsTheStreamAndReportsIt() async throws {
        let fatal = Mutex<JMAPError?>(nil)
        let fake = FakeJMAPServer(extraRoutes: { request in
            request.url.path == "/jmap/eventsource" ? .json(#"{"error":"Unauthorized"}"#, status: 401) : nil
        })
        let stream = fake.client().stateChanges(backoff: .none, onFatalError: { error in fatal.withLock { $0 = error } })
        var count = 0
        for await _ in stream { count += 1 }
        #expect(count == 0)
        #expect(fatal.withLock { $0 } == .http(.unauthorized(body: Data())))
        #expect(fake.requests.filter { $0.url.path == "/jmap/eventsource" }.count == 1)
    }

    @Test func cancellingStopsReconnecting() async throws {
        let connections = Counter(0)
        let fake = FakeJMAPServer(extraRoutes: { request in
            guard request.url.path == "/jmap/eventsource" else { return nil }
            _ = connections.next()
            return .stream(chunks: [Self.ping])
        })
        let stream = fake.client().stateChanges(backoff: EventSourceBackoff(initial: .milliseconds(20), maximum: .milliseconds(20)))
        let consumer = Task {
            for await _ in stream {}
        }
        try await Task.sleep(for: .milliseconds(150))
        consumer.cancel()
        await consumer.value
        let after = connections.next()
        try await Task.sleep(for: .milliseconds(150))
        // No more connections once the consumer is gone (one request may have been under way).
        #expect(connections.next() <= after + 2)
        #expect(after >= 2)
    }

    @Test func backoffDoublesUpToTheMaximum() {
        let backoff = EventSourceBackoff(initial: .seconds(1), maximum: .seconds(5))
        #expect(backoff.next(after: .seconds(1)) == .seconds(2))
        #expect(backoff.next(after: .seconds(4)) == .seconds(5))
        #expect(backoff.next(after: .seconds(5)) == .seconds(5))
    }
}

final class Counter: Sendable {
    private let value: Mutex<Int>
    init(_ initial: Int) { value = Mutex(initial) }
    func next() -> Int { value.withLock { $0 += 1; return $0 } }
}
