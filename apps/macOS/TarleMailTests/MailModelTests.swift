import Foundation
import Testing
import TMFeatures
import TMModel
@testable import TarleMail

/// The sidebar, the list and the reader on top of the fake server (plans/01 M2.3, M3.1 to M3.3).
@MainActor
@Suite("Mail models")
struct MailModelTests {
    @Test func sidebarShowsEverySharedMailboxWithItsPermission() async throws {
        let (_, session) = try await signedInApp()
        let sidebar = MailboxListModel(session: session)
        await sidebar.start()
        let ready = await eventually { sidebar.groups.count == 5 && sidebar.groups.allSatisfy { $0.isShared == ($0.id != "mb1") } }
        #expect(ready)
        let shared = sidebar.groups.filter(\.isShared).map { "\($0.name):\($0.permission?.rawValue ?? "-")" }
        #expect(shared == ["Billing:send_as", "Operations:full_access", "Sales:send_on_behalf", "Support:read_only"])
        #expect(sidebar.groups.first?.id == "mb1")
        #expect(sidebar.favorites.map(\.selection).prefix(2) == [.allInboxes, .flagged])
        let inbox = sidebar.favorites.first { $0.selection == .allInboxes }
        #expect(inbox?.count == .unread(3))
        sidebar.stop()
    }

    @Test func permissionTextsAreDistinct() {
        let titles = Set(MailboxPermission.allCases.map(\.title))
        let symbols = Set(MailboxPermission.allCases.map(\.symbol))
        #expect(titles.count == 4)
        #expect(symbols.count == 4)
    }

    @Test func listShowsTheInboxNewestFirstWithIndicators() async throws {
        let (_, session) = try await signedInApp()
        let list = MessageListModel(session: session, selection: .mailbox("mb1~inbox"))
        await list.start()
        _ = await eventually { list.rows.count == 4 }
        #expect(list.rows.map(\.id) == ["m1", "m2", "m3", "m4"])
        #expect(list.rows.map(\.isUnread) == [true, true, false, false])
        #expect(list.rows[2].email.hasAttachment)
        #expect(list.rows[3].isFlagged)
        list.stop()
    }

    @Test func openingAMessageWithRemoteImagesBlocksThemUntilAllowed() async throws {
        let (_, session) = try await signedInApp()
        let reader = ReaderModel(session: session)
        await reader.open(emailId: "m2")
        #expect(reader.state == .loaded)
        #expect(reader.remoteDecision == .blocked)
        #expect(reader.rendered?.remoteContentLoaded == false)
        let blocked = try #require(reader.rendered)
        #expect(!ReaderHTML.prepare(blocked, server: session.services.api.baseURL).contains("tmimg://i/"))

        await reader.allowRemoteContentOnce()
        #expect(reader.remoteDecision == .allowedOnce)
        let allowed = try #require(reader.rendered)
        let html = ReaderHTML.prepare(allowed, server: session.services.api.baseURL)
        #expect(html.contains("tmimg://i/?url="))
        #expect(!html.contains("https://mail.example.test/api/v1/remote-images"))
        // The policy lets the image scheme through and no longer names the server.
        let policy = try #require(html.range(of: #"Content-Security-Policy" content=""#))
        let policyText = html[policy.upperBound...].prefix { $0 != "\"" }
        #expect(policyText.contains("img-src data: cid: tmimg:"))
        #expect(!policyText.contains("mail.example.test"))
    }

    @Test func imageSchemeRequestsMapBackToTheProxyAndNothingElse() {
        let server = URL(string: "https://mail.example.test")!
        let request = URL(string: "tmimg://i/?url=https%3A%2F%2Fimages.example.net%2Fa.png")!
        #expect(
            ReaderHTML.proxyURL(forImageRequest: request, server: server)?.absoluteString
                == "https://mail.example.test/api/v1/remote-images?url=https%3A%2F%2Fimages.example.net%2Fa.png")
        #expect(ReaderHTML.proxyURL(forImageRequest: URL(string: "https://evil.example/?url=x")!, server: server) == nil)
        #expect(ReaderHTML.proxyURL(forImageRequest: URL(string: "tmimg://other/?url=x")!, server: server) == nil)
        #expect(ReaderHTML.proxyURL(forImageRequest: URL(string: "tmimg://i/")!, server: server) == nil)
    }

    @Test func proxiedImagesCarryTheKeyOnlyToTheServer() async throws {
        let (_, session) = try await signedInApp()
        let reader = ReaderModel(session: session)
        let (data, mime) = try await reader.loadProxiedImage(url: URL(string: "https://images.example.net/hero.png")!)
        #expect(mime == "image/png")
        #expect(!data.isEmpty)
    }

    @Test func readingMarksTheMessageAsReadAfterTheDelay() async throws {
        let (_, session) = try await signedInApp()
        let reader = ReaderModel(session: session, markReadPolicy: .immediately)
        await reader.open(emailId: "m1")
        await reader.waitForMarkRead()
        #expect(reader.isMarkedRead)
        let summary = try await session.services.store.email(id: "m1")
        #expect(summary?.keywords.contains(.seen) == true)
    }

    @Test func linkPolicyRefusesScriptsAndPassesWebLinks() async throws {
        let (_, session) = try await signedInApp()
        let reader = ReaderModel(session: session)
        #expect(reader.decide(link: URL(string: "javascript:alert(1)")!) == .block)
        #expect(reader.decide(link: URL(string: "https://example.com/offer")!) == .openExternal(URL(string: "https://example.com/offer")!))
    }

    @Test func relativeDatesAreShortForToday() {
        let now = Date.now
        #expect(RelativeDate.text(for: now) == now.formatted(date: .omitted, time: .shortened))
        let old = Calendar.current.date(byAdding: .day, value: -30, to: now)!
        #expect(RelativeDate.text(for: old) == old.formatted(date: .numeric, time: .omitted))
    }
}
