import AppKit
import Darwin
import Foundation
import TMFeatures
import TMMailContent
import TMModel
import TMServerAPI
import TMStore
import TMSync
import XCTest
@testable import TarleMail

/// The performance budgets of plans/01 M7.4, measured in the app process of the hosted tests (method and numbers:
/// docs/perf/macos.md). Each test prints one `PERF` line with its samples. The budgets are asserted on the median, so
/// one slow sample on a busy machine does not fail a run.
@MainActor
final class PerformanceTests: XCTestCase {
    /// Cold start to the list with a cache: below one second (plans/01 M7.4).
    static let coldStartBudget = Duration.milliseconds(1_000)
    /// Switching between messages whose bodies are cached: below 100 ms.
    static let switchBudget = Duration.milliseconds(100)
    /// Memory with 50 000 cached messages: below 400 MB.
    static let memoryBudgetMB = 400.0
    static let cachedMessages = 50_000

    // MARK: Fixture

    private struct Cache {
        var configuration: AppEnvironmentConfiguration
        var accountID: AccountID
        var directory: URL
        var inbox: [String]
    }

    private static let owner = UITesting.signedInEmail

    /// A container on disk with a signed-in account whose database holds `count` messages in ten folders, like a Mac
    /// that synced for a while. The sync states are set, so the first pass is a delta pass as after any restart.
    private func makeCache(count: Int, bodies: Int = 0) async throws -> Cache {
        var configuration = UITesting.configuration(signedIn: true)
        configuration.container = FileManager.default.temporaryDirectory.appending(path: "TarleMailPerf-\(UUID().uuidString)")
        let http = configuration.http
        configuration.makeServices = { _, credential, directory in
            let store = try AccountStore(directory: directory)
            let service = FakeMailService(owner: credential.email)
            let engine = SyncEngine(store: store, service: service)
            let permissions = PermissionBook()
            let outbox = OutboxProcessor(
                store: store, service: service, reconciler: engine, configuration: OutboxConfiguration(undoDelay: .seconds(10)),
                permissions: permissions)
            let api = ServerAPIClient(baseURL: credential.serverURL, credential: credential.bearer, http: http)
            return AccountServices(
                store: store, engine: engine, outbox: outbox, backend: FakeBackend(owner: credential.email), api: api,
                http: http, permissions: permissions)
        }
        let accountID = AccountID(rawValue: "u-\(Self.owner)")
        let directory = configuration.directory(for: accountID)
        let folders = ["mb1~inbox", "mb1~archive", "mb1~sent", "mb1~junk", "mb1~trash", "mb1~f~projects", "mb1~f~projects2024"]
            + ["mb2~inbox", "mb3~inbox", "mb4~inbox"]
        var inbox: [String] = []
        do {
            let store = try AccountStore(directory: directory)
            try await store.upsertMailboxes(FakeMailbox.mailboxes())
            let now = Date()
            var written = 0
            while written < count {
                let batch = (written..<min(written + 1_000, count)).map { number -> EmailSummary in
                    let folder = folders[number % folders.count]
                    return EmailSummary(
                        id: "p\(number)", threadId: "pt\(number)", mailboxIds: [folder], keywords: number % 7 == 0 ? [] : [.seen],
                        from: [EmailAddress(name: "Sender \(number % 300)", email: "sender\(number % 300)@example.test")],
                        to: [EmailAddress(name: "Ada", email: Self.owner)], subject: "Message number \(number) about the quarterly plan",
                        receivedAt: now.addingTimeInterval(-Double(number) * 60), preview: "Preview of message \(number): " + String(repeating: "lorem ipsum ", count: 12),
                        hasAttachment: number % 11 == 0, size: 4_096)
                }
                try await store.upsertEmails(batch)
                inbox += batch.filter { $0.mailboxIds.contains("mb1~inbox") }.map(\.id)
                written += batch.count
            }
            for id in inbox.prefix(bodies) {
                try await store.storeBody(EmailBody(emailId: id, text: nil, html: Self.html(for: id), cc: [], attachments: [], fetchedAt: now))
            }
            for key in ["Mailbox", "Email", "Thread"] { try await store.setSyncState("s1", for: key) }
        }
        return Cache(configuration: configuration, accountID: accountID, directory: directory, inbox: inbox)
    }

    /// About 20 KB of HTML like a newsletter: headings, paragraphs, a table, links and an image.
    private static func html(for id: String) -> String {
        let paragraph = "<p>Dear reader, this is the text of message \(id). It has <b>bold</b>, <i>italic</i> and a <a href=\"https://example.com/offer\">link</a> in it, and it goes on for a while so that the page has a realistic size.</p>"
        let rows = (0..<30).map { "<tr><td>Item \($0)</td><td>\($0 * 3).00</td><td><a href=\"https://example.com/item/\($0)\">View</a></td></tr>" }.joined()
        return "<html><body><h1>Newsletter \(id)</h1>" + String(repeating: paragraph, count: 40) + "<table>\(rows)</table><img src=\"https://images.example.net/hero.png\" width=\"600\" height=\"200\" alt=\"Hero\"></body></html>"
    }

    // MARK: Helpers

    /// The footprint of this process in MB (`phys_footprint`, what Activity Monitor calls Memory).
    private static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }

    private func report(_ name: String, _ samples: [Double], budget: Double) -> Double {
        let sorted = samples.sorted()
        let median = sorted[sorted.count / 2]
        let list = samples.map { String(format: "%.1f", $0) }.joined(separator: ", ")
        print(String(format: "PERF %@ median=%.1f ms max=%.1f ms budget=%.0f ms samples=[%@]", name, median, sorted.last ?? 0, budget, list))
        return median
    }

    private func removeCache(_ cache: Cache) {
        try? FileManager.default.removeItem(at: cache.configuration.container)
    }

    // MARK: Cold start

    /// A new app model opens the account from the cache and the first page of All Inboxes is on screen. The process start
    /// and the window itself are not in it; Instruments shows them next to the `Restore` signpost.
    func testColdStartToTheListWithACache() async throws {
        let cache = try await makeCache(count: 5_000)
        defer { removeCache(cache) }
        var samples: [Double] = []
        for _ in 0..<7 {
            let started = ContinuousClock.now
            let app = AppModel(configuration: cache.configuration)
            await app.restore()
            let window = MailWindowModel(environment: app.environment)
            window.attach(to: app.environment.activeSession, restoring: .allInboxes)
            while window.list?.rows.isEmpty ?? true { try await Task.sleep(for: .milliseconds(1)) }
            samples.append(Self.milliseconds(ContinuousClock.now - started))
            XCTAssertEqual(window.list?.rows.count, 100)
            await app.environment.sessions.first?.stop()
        }
        let median = report("coldStartToList cache=5000", samples, budget: Self.milliseconds(Self.coldStartBudget))
        XCTAssertLessThan(median, Self.milliseconds(Self.coldStartBudget))
    }

    // MARK: Message switch

    /// Opening the next message whose body is cached: the reader model alone, and with the web view that shows it.
    func testSwitchingBetweenCachedMessages() async throws {
        let cache = try await makeCache(count: 5_000, bodies: 40)
        defer { removeCache(cache) }
        let app = AppModel(configuration: cache.configuration)
        await app.restore()
        let session = try XCTUnwrap(app.environment.activeSession)
        let reader = ReaderModel(
            session: session, markReadPolicy: .never, linkPolicy: .init(allowsCalls: false), imageScheme: ReaderModel.imageScheme)
        let controller = MailWebController(reader: reader)
        controller.webView.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        // Warm up: the first message pays for the renderer and the web content process.
        await reader.open(emailId: cache.inbox[0])
        if let rendered = reader.rendered {
            controller.show(ReaderHTML.prepare(rendered))
            await controller.loaded()
        }
        var model: [Double] = []
        var withWebView: [Double] = []
        for id in cache.inbox.dropFirst().prefix(39) {
            let started = ContinuousClock.now
            await Performance.interval("MessageSwitch") { await reader.open(emailId: id) }
            let modelDone = ContinuousClock.now
            model.append(Self.milliseconds(modelDone - started))
            XCTAssertEqual(reader.state, .loaded)
            guard let rendered = reader.rendered else { return XCTFail("nothing rendered for \(id)") }
            controller.show(ReaderHTML.prepare(rendered))
            await controller.loaded()
            withWebView.append(Self.milliseconds(ContinuousClock.now - started))
        }
        _ = report("messageSwitch reader-model", model, budget: Self.milliseconds(Self.switchBudget))
        let median = report("messageSwitch with-web-view", withWebView, budget: Self.milliseconds(Self.switchBudget))
        XCTAssertLessThan(median, Self.milliseconds(Self.switchBudget))
        await session.stop()
    }

    // MARK: Memory

    /// 50 000 cached messages, the account open and the first page listed.
    func testMemoryWithFiftyThousandCachedMessages() async throws {
        let cache = try await makeCache(count: Self.cachedMessages)
        defer { removeCache(cache) }
        let before = Self.footprintMB()
        let app = AppModel(configuration: cache.configuration)
        await app.restore()
        let window = MailWindowModel(environment: app.environment)
        window.attach(to: app.environment.activeSession, restoring: .allInboxes)
        while window.list?.rows.isEmpty ?? true { try await Task.sleep(for: .milliseconds(1)) }
        // Scroll through a few pages like a user does.
        for _ in 0..<5 { await window.list?.loadOlder() }
        let after = Self.footprintMB()
        print(String(format: "PERF memory cached=%d footprint-before-open=%.0f MB footprint-after=%.0f MB delta=%.0f MB budget=%.0f MB",
                     Self.cachedMessages, before, after, after - before, Self.memoryBudgetMB))
        XCTAssertLessThan(after, Self.memoryBudgetMB)
        await app.environment.sessions.first?.stop()
    }
}
