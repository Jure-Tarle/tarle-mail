import Foundation
import Testing
import TMJMAP
import TMMailContent
import TMModel
import TMNetworking
import TMStore
@testable import TMFeatures

func detail(
    _ summary: EmailSummary, html: String? = nil, text: String? = "Hello", messageId: [String] = ["orig@example.com"],
    references: [String] = [], cc: [EmailAddress] = [], replyTo: [EmailAddress] = [], attachments: [TMModel.Attachment] = []
) -> EmailDetail {
    EmailDetail(
        summary: summary, cc: cc, replyTo: replyTo, messageId: messageId, references: references, textBody: text,
        htmlBody: html, attachments: attachments)
}

private let trackerHTML = #"<p>Hi</p><img src="https://tracker.example/p.gif" width="1" height="1"><img src="https://cdn.example/logo.png">"#

@MainActor
struct ReaderModelTests {
    private func seed(_ f: Fixture) async throws {
        try await f.store.upsertEmails([
            email("e1", at: 100, from: "bob@example.com"), email("e2", at: 90, keywords: [.seen]),
            email("x1", in: sharedInbox, at: 95),
        ])
    }

    private func reader(_ f: Fixture, policy: MarkReadPolicy = .never) -> ReaderModel {
        ReaderModel(session: f.session, markReadPolicy: policy, sleep: instantSleep)
    }

    // MARK: Loading

    @Test func fetchesTheBodyOnceAndThenReadsItFromTheCache() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setDetail(detail(email("e1", at: 100), html: "<p>Hello <b>Bob</b></p>"))
        let model = reader(f)

        await model.open(emailId: "e1")
        #expect(model.state == .loaded)
        #expect(model.rendered?.html.contains("<b>Bob</b>") == true)
        #expect(f.backend.detailCalls == 1)
        #expect(try await f.store.body(emailId: "e1")?.html == "<p>Hello <b>Bob</b></p>")

        model.close()
        f.backend.setDetailError(JMAPError.http(.transport(.notConnectedToInternet)))
        await model.open(emailId: "e1")
        #expect(model.state == .loaded && f.backend.detailCalls == 1)
    }

    /// SwiftUI cancels a view's task when the view goes away for a moment; the message then showed a failure.
    @Test func aCancelledOpenStillLoadsTheMessage() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setDetail(detail(email("e1", at: 100), text: "Hello"))
        let model = reader(f)
        let open = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await model.open(emailId: "e1")
        }
        await open.value
        #expect(model.state == .loaded)
        #expect(try await f.store.body(emailId: "e1") != nil)
    }

    @Test func plainTextBodyIsRenderedToo() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setDetail(detail(email("e1", at: 100), text: "Line one\nhttps://example.com"))
        let model = reader(f)
        await model.open(emailId: "e1")
        #expect(model.rendered?.html.contains("Line one") == true)
        #expect(model.remoteDecision == .notNeeded)
    }

    @Test func missingBodyOfflineIsAFailure() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setDetailError(JMAPError.http(.transport(.notConnectedToInternet)))
        let model = reader(f)
        await model.open(emailId: "e1")
        #expect(model.state == .failed(.offline))
        #expect(model.rendered == nil)
    }

    @Test func unknownMessageAndForbiddenAreDistinctStates() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        let model = reader(f)
        await model.open(emailId: "e1")
        #expect(model.state == .failed(.notFound))
        f.backend.setDetailError(JMAPError.http(.forbidden(body: Data())))
        await model.open(emailId: "e1")
        #expect(model.state == .failed(.forbidden))
        f.backend.setDetailError(JMAPError.http(.unauthorized(body: Data())))
        await model.open(emailId: "e1")
        #expect(model.state == .failed(.unauthorized))
    }

    @Test func closeForgetsTheMessage() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setDetail(detail(email("e1", at: 100)))
        let model = reader(f)
        await model.open(emailId: "e1")
        model.close()
        #expect(model.state == .idle && model.detail == nil && model.rendered == nil && model.emailId == nil)
    }

    @Test func repliesNeedHeadersACachedBodyDoesNotHave() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        try await f.store.storeBody(EmailBody(emailId: "e1", text: "cached", fetchedAt: f.clock.now))
        f.backend.setDetail(detail(email("e1", at: 100), messageId: ["real-id@example.com"]))
        let model = reader(f)
        await model.open(emailId: "e1")
        #expect(f.backend.detailCalls == 0 && model.detail?.messageId == [])
        let complete = try await model.completeDetail()
        #expect(complete.messageId == ["real-id@example.com"] && f.backend.detailCalls == 1)
    }

    // MARK: Remote content

    @Test func remoteContentIsBlockedUntilTheUserDecides() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.http.json("GET", "/api/v1/settings/remote-content", #"{"mode":"ask"}"#)
        f.backend.setDetail(detail(email("e1", at: 100, from: "bob@example.com"), html: trackerHTML))
        let model = reader(f)
        await model.open(emailId: "e1")

        let rendered = try #require(model.rendered)
        #expect(rendered.hasRemoteContent && !rendered.remoteContentLoaded)
        #expect(model.remoteDecision == .blocked)
        #expect(!rendered.html.contains("remote-images"))

        await model.allowRemoteContentOnce()
        #expect(model.remoteDecision == .allowedOnce)
        let loaded = try #require(model.rendered)
        #expect(loaded.remoteContentLoaded)
        // Only the server proxy is ever referenced, never the remote host.
        #expect(loaded.html.contains("https://mail.example.test/api/v1/remote-images?url="))
        #expect(!loaded.html.contains("src=\"https://tracker.example"))
    }

    @Test func accountSettingCanAllowRemoteContent() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setDetail(detail(email("e1", at: 100, from: "bob@example.com"), html: trackerHTML))
        f.http.json("GET", "/api/v1/settings/remote-content", #"{"mode":"allow"}"#)
        let model = reader(f)
        await model.open(emailId: "e1")
        #expect(model.remoteDecision == .allowedAlways && model.rendered?.remoteContentLoaded == true)

        f.http.json("GET", "/api/v1/settings/remote-content", #"{"mode":"new_sender","senderAllowed":true}"#)
        await model.open(emailId: "e1")
        #expect(model.remoteDecision == .allowedForSender)
        let query = f.http.requests("GET", "/api/v1/settings/remote-content").last?.url.query
        #expect(query == "sender=bob@example.com" || query == "sender=bob%40example.com")

        f.http.json("GET", "/api/v1/settings/remote-content", #"{"mode":"new_sender","senderAllowed":false}"#)
        await model.open(emailId: "e1")
        #expect(model.remoteDecision == .blocked)
    }

    @Test func alwaysAllowSavesTheSenderOnTheServer() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setDetail(detail(email("e1", at: 100, from: "bob@example.com"), html: trackerHTML))
        f.http.json("GET", "/api/v1/settings/remote-content", #"{"mode":"ask"}"#)
        f.http.json("POST", "/api/v1/settings/remote-content", #"{"ok":true}"#)
        let model = reader(f)
        await model.open(emailId: "e1")
        await model.alwaysAllowRemoteContentFromSender()
        #expect(model.remoteDecision == .allowedForSender && model.rendered?.remoteContentLoaded == true)
        let body = try #require(f.http.requests("POST", "/api/v1/settings/remote-content").first?.body)
        #expect(String(decoding: body, as: UTF8.self).contains("bob@example.com"))
    }

    /// "Always for This Sender" is offered in every mode, so a sender saved with it loads without asking even while
    /// the account asks for everyone else; otherwise the user has to confirm the same sender again on every message.
    @Test func aSavedSenderLoadsWithoutAskingInAskMode() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setDetail(detail(email("e1", at: 100, from: "bob@example.com"), html: trackerHTML))
        f.http.on("GET", "/api/v1/settings/remote-content") { request in
            let body = request.url.query?.contains("senders=1") == true
                ? #"{"mode":"ask","senders":["bob@example.com"]}"# : #"{"mode":"ask"}"#
            return HTTPResponse(status: 200, headers: [:], body: Data(body.utf8))
        }
        let model = reader(f)
        await model.open(emailId: "e1")
        #expect(model.remoteDecision == .allowedForSender && model.rendered?.remoteContentLoaded == true)

        f.backend.setDetail(detail(email("e1", at: 100, from: "eve@example.com"), html: trackerHTML))
        try await f.store.upsertEmails([email("e1", at: 100, from: "eve@example.com")])
        await model.open(emailId: "e1")
        #expect(model.remoteDecision == .blocked)
    }

    @Test func alwaysAllowFailsVisiblyAndKeepsBlocking() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setDetail(detail(email("e1", at: 100, from: "bob@example.com"), html: trackerHTML))
        f.http.json("GET", "/api/v1/settings/remote-content", #"{"mode":"ask"}"#)
        f.http.fail("POST", "/api/v1/settings/remote-content", .transport(.notConnectedToInternet))
        let model = reader(f)
        await model.open(emailId: "e1")
        await model.alwaysAllowRemoteContentFromSender()
        #expect(model.remoteDecision == .blocked && model.settingsFailure == .offline)
    }

    @Test func appPasswordAccountsCanOnlyLoadOnce() async throws {
        let f = try await Fixture.make(
            keyKind: .legacy, scopes: ["jmap"], profile: profileJSON(keyKind: "legacy", scopes: ["jmap"]))
        try await seed(f)
        f.backend.setDetail(detail(email("e1", at: 100, from: "bob@example.com"), html: trackerHTML))
        let model = reader(f)
        await model.open(emailId: "e1")
        #expect(model.remoteDecision == .blocked)
        #expect(f.http.requests("GET", "/api/v1/settings/remote-content").isEmpty)
        await model.alwaysAllowRemoteContentFromSender()
        #expect(model.settingsFailure == .forbidden && model.remoteDecision == .blocked)
        await model.allowRemoteContentOnce()
        #expect(model.remoteDecision == .allowedOnce)
    }

    // MARK: Image proxy

    private func imageResponse(_ f: Fixture, type: String = "image/png") {
        f.http.on("GET", "/api/v1/remote-images") { _ in
            HTTPResponse(status: 200, headers: ["Content-Type": type], body: Data([1, 2, 3]))
        }
    }

    @Test func proxiedImageIsLoadedWithTheKeyFromTheServerOnly() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        imageResponse(f, type: "image/png; charset=binary")
        let model = reader(f)
        let (data, mime) = try await model.loadProxiedImage(url: URL(string: "https://cdn.example/logo.png?a=1&b=2")!)
        #expect(data == Data([1, 2, 3]) && mime == "image/png")
        let request = try #require(f.http.requests("GET", "/api/v1/remote-images").first)
        #expect(request.url.host() == "mail.example.test")
        #expect(request.credential == Credential(bearerKey: "ep_test_key"))
        #expect(request.url.absoluteString.contains("url=https%3A%2F%2Fcdn.example%2Flogo.png%3Fa%3D1%26b%3D2"))
    }

    @Test func aProxyUrlFromTheRendererIsUsedAsIs() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        imageResponse(f)
        let model = reader(f)
        let proxied = URL(string: "https://mail.example.test/api/v1/remote-images?url=https%3A%2F%2Fcdn.example%2Fa.png")!
        _ = try await model.loadProxiedImage(url: proxied)
        #expect(f.http.requests("GET", "/api/v1/remote-images").first?.url == proxied)
    }

    @Test func theKeyNeverGoesToAnotherHost() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        imageResponse(f)
        let model = reader(f)
        // Looks like the proxy path, but on a foreign host: it is treated as a remote image and goes through the server.
        let spoof = URL(string: "https://evil.example/api/v1/remote-images?url=x")!
        _ = try await model.loadProxiedImage(url: spoof)
        let request = try #require(f.http.requests("GET", "/api/v1/remote-images").first)
        #expect(request.url.host() == "mail.example.test")
        #expect(request.url.absoluteString.contains("evil.example"))
    }

    @Test func onlyHttpImagesAndOnlyImagesAreLoaded() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        imageResponse(f, type: "text/html")
        let model = reader(f)
        await #expect(throws: ReaderError.unsupportedImageURL) {
            try await model.loadProxiedImage(url: URL(string: "file:///etc/passwd")!)
        }
        await #expect(throws: ReaderError.unsupportedImageURL) {
            try await model.loadProxiedImage(url: URL(string: "data:image/png;base64,AAAA")!)
        }
        await #expect(throws: ReaderError.notAnImage(mimeType: "text/html")) {
            try await model.loadProxiedImage(url: URL(string: "https://cdn.example/a.png")!)
        }
        f.http.fail("GET", "/api/v1/remote-images", .forbidden(body: Data()))
        await #expect(throws: LoadFailure.forbidden) {
            try await model.loadProxiedImage(url: URL(string: "https://cdn.example/a.png")!)
        }
    }

    // MARK: Mark as read

    @Test func openingMarksReadAccordingToThePolicy() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setDetail(detail(email("e1", at: 100)))
        let model = reader(f, policy: .after(.seconds(1)))
        await model.open(emailId: "e1")
        await model.waitForMarkRead()
        #expect(model.isMarkedRead)
        #expect(try await f.store.email(id: "e1")?.isUnread == false)
        await f.session.services.outbox.process()
        #expect(f.service.updates.first?.1 == .keywords(add: [.seen], remove: []))
    }

    @Test func immediatePolicyDoesNotWait() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setDetail(detail(email("e1", at: 100)))
        let model = ReaderModel(session: f.session, markReadPolicy: .immediately, sleep: neverSleep)
        await model.open(emailId: "e1")
        await model.waitForMarkRead()
        #expect(model.isMarkedRead)
    }

    @Test func neverPolicyAndReadMessagesStayUntouched() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setDetail(detail(email("e1", at: 100)))
        f.backend.setDetail(detail(email("e2", at: 90, keywords: [.seen])))
        let never = reader(f, policy: .never)
        await never.open(emailId: "e1")
        await never.waitForMarkRead()
        #expect(try await f.store.email(id: "e1")?.isUnread == true)

        let immediately = reader(f, policy: .immediately)
        await immediately.open(emailId: "e2")
        await immediately.waitForMarkRead()
        #expect(try await f.store.outbox().isEmpty)
    }

    @Test func closingBeforeTheTimerCancelsMarkRead() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setDetail(detail(email("e1", at: 100)))
        let model = ReaderModel(session: f.session, markReadPolicy: .after(.seconds(1)), sleep: neverSleep)
        await model.open(emailId: "e1")
        model.close()
        await model.waitForMarkRead()
        #expect(try await f.store.email(id: "e1")?.isUnread == true)
    }

    /// Opening marks read when the message is opened, not once it has loaded: leaving at once still counts.
    @Test func leavingWhileTheMessageLoadsStillMarksItRead() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        try await seed(f)
        f.backend.setDetail(detail(email("e1", at: 100)))
        f.backend.holdDetail()
        let model = ReaderModel(session: f.session, markReadPolicy: .immediately, sleep: neverSleep)
        let opening = Task { await model.open(emailId: "e1") }
        while f.backend.detailCalls == 0 { await Task.yield() }
        model.close()
        f.backend.releaseDetail()
        await opening.value
        await model.waitForMarkRead()
        #expect(try await f.store.email(id: "e1")?.isUnread == false)
    }

    @Test func readOnlyMailboxIsNeverMarkedRead() async throws {
        let f = try await Fixture.make(profile: profileJSON(sharedPermission: "read_only"))
        try await seed(f)
        f.backend.setDetail(detail(email("x1", in: sharedInbox, at: 95)))
        let model = reader(f, policy: .immediately)
        await model.open(emailId: "x1")
        await model.waitForMarkRead()
        #expect(try await f.store.email(id: "x1")?.isUnread == true)
        #expect(try await f.store.outbox().isEmpty)
    }

    // MARK: Links

    @Test func linkDecisionsFollowTheLinkPolicy() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let model = reader(f)
        #expect(model.decide(link: URL(string: "javascript:alert(1)")!) == .block)
        #expect(model.decide(link: URL(string: "https://example.com/a")!) == .openExternal(URL(string: "https://example.com/a")!))
        #expect(model.decide(link: URL(string: "tel:+4930123456")!) == .block)
        guard case .compose(let components) = model.decide(link: URL(string: "mailto:a@b.c?subject=Hi")!) else {
            Issue.record("expected compose")
            return
        }
        #expect(components.to == ["a@b.c"] && components.subject == "Hi")
        let phone = ReaderModel(session: f.session, linkPolicy: LinkPolicy(allowsCalls: true))
        #expect(phone.decide(link: URL(string: "tel:+4930123456")!) == .confirmCall(URL(string: "tel:+4930123456")!))
    }
}
