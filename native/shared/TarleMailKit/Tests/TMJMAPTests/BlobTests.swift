import Foundation
import Testing
import TMModel
import TMNetworking
@testable import TMJMAP

@Suite struct BlobTests {
    private static let uploadResponse = #"{"accountId":"usr_1","blobId":"up~upl_7","type":"application/pdf","size":5}"#

    // MARK: Upload (AC6)

    @Test func uploadOver10MBIsRejectedBeforeSending() async throws {
        let fake = FakeJMAPServer()
        let client = fake.client()
        let tooBig = Data(count: 10 * 1024 * 1024 + 1)
        do {
            _ = try await client.upload(tooBig, type: "application/pdf", name: "big.pdf")
            Issue.record("expected an error")
        } catch let error as JMAPError {
            #expect(error == .uploadTooLarge(size: 10 * 1024 * 1024 + 1, limit: 10 * 1024 * 1024))
        }
        #expect(fake.requests.filter { $0.url.path.hasPrefix("/jmap/upload") }.isEmpty)
    }

    @Test func uploadOfExactly10MBIsSent() async throws {
        let fake = FakeJMAPServer(extraRoutes: { request in
            request.url.path.hasPrefix("/jmap/upload") ? .json(Self.uploadResponse, status: 201) : nil
        })
        _ = try await fake.client().upload(Data(count: 10 * 1024 * 1024), type: "application/octet-stream")
        #expect(fake.requests.last?.body.count == 10 * 1024 * 1024)
    }

    @Test func uploadSendsTypeNameAndKeyAndDecodesTheBlob() async throws {
        let fake = FakeJMAPServer(extraRoutes: { request in
            request.url.path.hasPrefix("/jmap/upload") ? .json(Self.uploadResponse, status: 201) : nil
        })
        let response = try await fake.client().upload(Data("hello".utf8), type: "application/pdf", name: "Büro Plan.pdf")

        #expect(response.blobId == BlobRef(kind: .upload, id: "upl_7"))
        #expect(response.size == 5)
        let request = try #require(fake.requests.last)
        #expect(request.method == "POST")
        #expect(request.url.path == "/jmap/upload/usr_1")
        #expect(request.body == Data("hello".utf8))
        #expect(request.headers["Content-Type"] == "application/pdf")
        #expect(request.headers["Content-Disposition"] == "attachment; filename*=UTF-8''B%C3%BCro%20Plan.pdf")
        #expect(request.headers["Authorization"] == "Bearer key-1")
    }

    @Test func uploadIsNotRetried() async throws {
        let fake = FakeJMAPServer(extraRoutes: { request in
            request.url.path.hasPrefix("/jmap/upload") ? .response(status: 503) : nil
        })
        await #expect(throws: JMAPError.http(.server(status: 503, body: Data()))) {
            try await fake.client().upload(Data("x".utf8), type: "text/plain")
        }
        #expect(fake.requests.filter { $0.url.path.hasPrefix("/jmap/upload") }.count == 1)
    }

    @Test func uploadRespectsASmallerLimitFromTheSession() async throws {
        let fake = FakeJMAPServer(core: #"{"maxSizeUpload":10}"#)
        await #expect(throws: JMAPError.uploadTooLarge(size: 11, limit: 10)) {
            try await fake.client().upload(Data(count: 11), type: "text/plain")
        }
    }

    // MARK: Download

    @Test func downloadURLExpandsTheTemplate() async throws {
        let fake = FakeJMAPServer()
        let url = try await fake.client().downloadURL(
            blob: BlobRef(kind: .attachment, id: "att_9"), name: "Rechnung März/2026.pdf", type: "application/pdf"
        )
        #expect(
            url.absoluteString
                == "https://\(fake.host)/jmap/download/usr_1/att~att_9/Rechnung%20M%C3%A4rz%2F2026.pdf?type=application%2Fpdf"
        )
    }

    @Test func downloadStreamsToTheFileAndSendsTheKey() async throws {
        let payload = Data((0..<100_000).map { UInt8($0 % 251) })
        let fake = FakeJMAPServer(extraRoutes: { request in
            request.url.path.hasPrefix("/jmap/download/")
                ? .response(status: 200, headers: ["Content-Type": "application/pdf"], body: payload) : nil
        })
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("out.pdf")
        try Data("old".utf8).write(to: destination)

        try await fake.client().download(
            blob: BlobRef(kind: .attachment, id: "att_9"), name: "angebot.pdf", type: "application/pdf", to: destination
        )

        #expect(try Data(contentsOf: destination) == payload)
        let request = try #require(fake.requests.last)
        #expect(request.url.path == "/jmap/download/usr_1/att~att_9/angebot.pdf")
        #expect(request.url.query == "type=application%2Fpdf")
        #expect(request.headers["Authorization"] == "Bearer key-1")
    }

    @Test func downloadFailureLeavesNoFileAndIsTyped() async throws {
        let fake = FakeJMAPServer(extraRoutes: { request in
            request.url.path.hasPrefix("/jmap/download/") ? .response(status: 404, body: Data("Not found".utf8)) : nil
        })
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        await #expect(throws: JMAPError.http(.notFound(body: Data("Not found".utf8)))) {
            try await fake.client().download(blob: BlobRef(kind: .message, id: "m1"), name: "m1.eml", type: "message/rfc822", to: destination)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func downloadWithAnotherOriginRedirectDropsTheKey() async throws {
        let otherHost = "t\(UUID().uuidString.prefix(8).lowercased()).test"
        let other = StubURLProtocol.register(host: otherHost) { _ in .response(status: 200, body: Data("cdn".utf8)) }
        let fake = FakeJMAPServer(extraRoutes: { request in
            request.url.path.hasPrefix("/jmap/download/") ? .redirect(status: 302, location: "https://\(otherHost)/file") : nil
        })
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        try await fake.client().download(blob: BlobRef(kind: .attachment, id: "a"), name: "a", type: "text/plain", to: destination)

        #expect(try Data(contentsOf: destination) == Data("cdn".utf8))
        let forwarded = try #require(other.log.withLock { $0.first })
        #expect(forwarded.headers["Authorization"] == nil)
    }

    @Test func downloadRedirectToPlainHttpIsRefused() async throws {
        let fake = FakeJMAPServer(extraRoutes: { request in
            request.url.path.hasPrefix("/jmap/download/") ? .redirect(status: 302, location: "http://example.test/file") : nil
        })
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        await #expect(throws: JMAPError.http(.invalidRedirect)) {
            try await fake.client().download(blob: BlobRef(kind: .attachment, id: "a"), name: "a", type: "text/plain", to: destination)
        }
    }

    // MARK: URL templates

    @Test func templatesRejectUnknownVariables() {
        #expect(throws: JMAPError.self) { try JMAPSession.expand("https://x.test/{nope}", [:]) }
        #expect(throws: JMAPError.self) { try JMAPSession.expand("https://x.test/{open", [:]) }
    }

    @Test func originComparisonIgnoresDefaultPortsAndCase() {
        #expect(JMAPSession.origin(of: "HTTPS://Mail.Example.com/jmap/api") == JMAPSession.origin(of: "https://mail.example.com:443/x"))
        #expect(JMAPSession.origin(of: "https://mail.example.com:8443/x") != JMAPSession.origin(of: "https://mail.example.com/x"))
        #expect(JMAPSession.origin(of: "https://user@mail.example.com/x") == nil)
        #expect(JMAPSession.origin(of: "https://[::1]:8080/x") == "https://[::1]:8080")
    }
}
