import Foundation
import Synchronization
import TMJMAP
import TMModel
import TMStore
@testable import TMSync

let account = "mb1"
let inbox = "mb1~inbox"
let sent = "mb1~sent"
let drafts = "mb1~drafts"
let archive = "mb1~archive"
let trash = "mb1~trash"
let junk = "mb1~junk"
let folder = "mb1~f~projects"
let identityId = IdentityID(mailboxId: account, address: "jure@example.com")

func rights(maySubmit: Bool = true) -> MailboxRights {
    MailboxRights(
        mayReadItems: true, mayAddItems: true, mayRemoveItems: true, maySetSeen: true, maySetKeywords: true,
        mayCreateChild: true, mayRename: false, mayDelete: false, maySubmit: maySubmit)
}

func mailbox(_ id: String, role: SystemRole? = nil, maySubmit: Bool = true) -> Mailbox {
    Mailbox(
        id: id, name: id, parentId: id == account ? nil : account, role: role, sortOrder: 0, totalEmails: 0,
        unreadEmails: 0, myRights: rights(maySubmit: maySubmit))
}

func email(
    _ id: String, in mailboxId: String = inbox, at seconds: Double, thread: String? = nil, keywords: Set<Keyword> = [],
    subject: String? = nil
) -> EmailSummary {
    EmailSummary(
        id: id, threadId: thread ?? "t-\(id)", mailboxIds: [mailboxId], keywords: keywords,
        from: [EmailAddress(name: "Sender \(id)", email: "\(id)@example.com")], subject: subject ?? "Subject \(id)",
        receivedAt: Date(timeIntervalSince1970: 1_700_000_000 + seconds), preview: "Preview \(id)")
}

let identity = Identity(id: identityId, name: "Jure", email: "jure@example.com")

/// A server with one mailbox, its system folders, a user folder and one identity.
func makeServer(maySubmit: Bool = true) -> FakeMailServer {
    let server = FakeMailServer()
    server.addMailbox(mailbox(account, maySubmit: maySubmit))
    for (id, role) in [(inbox, SystemRole.inbox), (sent, .sent), (drafts, .drafts), (archive, .archive), (trash, .trash), (junk, .junk)] {
        server.addMailbox(mailbox(id, role: role, maySubmit: maySubmit))
    }
    server.addMailbox(mailbox(folder))
    server.setIdentities([identity])
    return server
}

/// Never returns unless cancelled, so retries and wake-ups only happen when a test asks for them. Records delays.
final class ManualSleep: Sendable {
    let delays = Mutex<[Duration]>([])

    var recorded: [Duration] { delays.withLock { $0 } }

    var closure: @Sendable (Duration) async throws -> Void {
        { [self] duration in
            delays.withLock { $0.append(duration) }
            try await Task.sleep(for: .seconds(86_400))
        }
    }
}

/// A clock the test moves forward.
final class TestClock: Sendable {
    let current = Mutex(Date(timeIntervalSince1970: 1_800_000_000))

    var now: Date { current.withLock { $0 } }

    func advance(_ seconds: TimeInterval) {
        current.withLock { $0 = $0.addingTimeInterval(seconds) }
    }

    var closure: @Sendable () -> Date { { [self] in now } }
}

final class TestNetwork: NetworkMonitor {
    let continuations = Mutex<[AsyncStream<Bool>.Continuation]>([])

    func reachability() -> AsyncStream<Bool> {
        let (stream, continuation) = AsyncStream<Bool>.makeStream()
        continuations.withLock { $0.append(continuation) }
        return stream
    }

    func send(_ reachable: Bool) {
        for continuation in continuations.withLock({ $0 }) { continuation.yield(reachable) }
    }

    var subscribers: Int { continuations.withLock { $0.count } }
}

struct FixedPermissions: MailboxPermissionProvider {
    var permission: MailboxPermission?

    func permission(forMailbox mailboxId: String) async -> MailboxPermission? { permission }
}

struct Harness {
    let server: FakeMailServer
    let store: AccountStore
    let engine: SyncEngine
    let outbox: OutboxProcessor
    let sleep: ManualSleep
    let clock: TestClock

    init(
        server: FakeMailServer = makeServer(), store: AccountStore? = nil, pageSize: Int = 100, maxChanges: Int = 500,
        undoDelay: Duration = .zero, permissions: (any MailboxPermissionProvider)? = nil,
        network: (any NetworkMonitor)? = nil, clock: TestClock = TestClock()
    ) throws {
        self.server = server
        let store = try store ?? AccountStore.inMemory()
        self.store = store
        let sleep = ManualSleep()
        self.sleep = sleep
        self.clock = clock
        engine = SyncEngine(
            store: store, service: server, configuration: SyncConfiguration(pageSize: pageSize, maxChanges: maxChanges),
            network: network, sleep: sleep.closure, now: clock.closure)
        outbox = OutboxProcessor(
            store: store, service: server, reconciler: engine, configuration: OutboxConfiguration(undoDelay: undoDelay),
            permissions: permissions, network: network, sleep: sleep.closure, now: clock.closure)
    }

    func draft(subject: String = "Hello", messageId: String = "\(UUID().uuidString)@tarle.test") -> Draft {
        Draft(
            identityId: identityId, to: [EmailAddress(email: "bob@example.com")], subject: subject, textBody: "Hi Bob",
            messageId: messageId, updatedAt: clock.now)
    }
}

/// Waits until `condition` holds, polling briefly; fails after about two seconds.
func eventually(_ condition: @Sendable () async throws -> Bool) async throws -> Bool {
    for _ in 0..<400 {
        if try await condition() { return true }
        try await Task.sleep(for: .milliseconds(5))
    }
    return try await condition()
}

extension SyncStatus {
    var isUpToDate: Bool {
        if case .upToDate = self { return true }
        return false
    }
}
