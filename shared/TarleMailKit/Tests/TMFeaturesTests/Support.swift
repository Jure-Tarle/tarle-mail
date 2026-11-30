import Foundation
import Synchronization
import TMAuth
import TMJMAP
import TMModel
import TMNetworking
import TMServerAPI
import TMStore
import TMSync
@testable import TMFeatures

// MARK: Fakes

/// An in-memory `HTTPClient`: answers by method and path, records every request.
final class FakeHTTP: HTTPClient, Sendable {
    typealias Handler = @Sendable (HTTPRequest) throws -> HTTPResponse

    private struct State {
        var routes: [String: Handler] = [:]
        var requests: [HTTPRequest] = []
    }

    private let state = Mutex(State())

    func on(_ method: String, _ path: String, _ handler: @escaping Handler) {
        state.withLock { $0.routes["\(method) \(path)"] = handler }
    }

    func json(_ method: String, _ path: String, _ body: String, status: Int = 200, headers: [String: String] = [:]) {
        on(method, path) { _ in HTTPResponse(status: status, headers: headers, body: Data(body.utf8)) }
    }

    func fail(_ method: String, _ path: String, _ error: HTTPError) {
        on(method, path) { _ in throw error }
    }

    func requests(_ method: String, _ path: String) -> [HTTPRequest] {
        state.withLock { $0.requests.filter { $0.method.rawValue == method && $0.url.path == path } }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let handler = state.withLock { state -> Handler? in
            state.requests.append(request)
            return state.routes["\(request.method.rawValue) \(request.url.path)"]
        }
        guard let handler else { throw HTTPError.notFound(body: Data()) }
        return try handler(request)
    }
}

/// An in-memory `AuthTransport` for the sign-in calls. Any status is a normal answer, like the real transport.
final class FakeAuthTransport: AuthTransport, Sendable {
    typealias Handler = @Sendable (HTTPRequest) throws -> HTTPResponse

    private struct State {
        var routes: [String: Handler] = [:]
        var requests: [HTTPRequest] = []
    }

    private let state = Mutex(State())

    func on(_ method: String, _ path: String, _ handler: @escaping Handler) {
        state.withLock { $0.routes["\(method) \(path)"] = handler }
    }

    func respond(_ method: String, _ path: String, status: Int, headers: [String: String] = [:], body: String = "") {
        on(method, path) { _ in HTTPResponse(status: status, headers: headers, body: Data(body.utf8)) }
    }

    func requests(_ method: String, _ path: String) -> [HTTPRequest] {
        state.withLock { $0.requests.filter { $0.method.rawValue == method && $0.url.path == path } }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let handler = state.withLock { state -> Handler? in
            state.requests.append(request)
            return state.routes["\(request.method.rawValue) \(request.url.path)"]
        }
        guard let handler else { throw AuthError.transport(.cannotConnectToHost) }
        return try handler(request)
    }
}

/// A small `MailService` that lets the sync engine and the outbox run: the server's mailboxes, identities and emails
/// (copied from the seeded store), the changes the outbox makes, and switches for the outcomes the tests need.
final class FakeMailService: MailService, Sendable {
    private struct State {
        var mailboxes: [Mailbox] = []
        var identities: [Identity] = []
        var emails: [String: EmailSummary] = [:]
        var updateOutcome: SetOutcome = .done
        var updatesHeld = false
        var createOutcome: CreateOutcome?
        var error: JMAPError?
        var updates: [(String, EmailChange)] = []
        var destroyed: [String] = []
        var drafts: [(draft: EmailDraft, messageId: String, destroying: [String])] = []
        var submissions: [String] = []
    }

    private let state = Mutex(State())

    var updates: [(String, EmailChange)] { state.withLock { $0.updates } }
    var destroyed: [String] { state.withLock { $0.destroyed } }
    var drafts: [(draft: EmailDraft, messageId: String, destroying: [String])] { state.withLock { $0.drafts } }
    var submissions: [String] { state.withLock { $0.submissions } }

    func load(mailboxes: [Mailbox], identities: [Identity], emails: [EmailSummary]) {
        state.withLock { state in
            state.mailboxes = mailboxes
            state.identities = identities
            state.emails = Dictionary(emails.map { ($0.id, $0) }) { first, _ in first }
        }
    }

    func setUpdateOutcome(_ outcome: SetOutcome) { state.withLock { $0.updateOutcome = outcome } }
    /// Keeps `update` waiting, so a test can look at the optimistic state before the outbox gets an answer.
    func holdUpdates(_ held: Bool) { state.withLock { $0.updatesHeld = held } }
    func setCreateOutcome(_ outcome: CreateOutcome?) { state.withLock { $0.createOutcome = outcome } }
    func setError(_ error: JMAPError?) { state.withLock { $0.error = error } }

    private func check() throws {
        if let error = state.withLock({ $0.error }) { throw error }
    }

    func snapshot() async throws -> ServerSnapshot {
        try check()
        return state.withLock {
            ServerSnapshot(mailboxes: $0.mailboxes, mailboxState: "m1", identities: $0.identities, emailState: "e1", threadState: "t1")
        }
    }

    func changes(_ request: ChangesRequest) async throws -> ChangesResponse {
        try check()
        func unchanged(_ since: String?) -> ChangeResult? {
            since.map {
                .changes(ChangeSet(oldState: $0, newState: $0, hasMoreChanges: false, created: [], updated: [], destroyed: []))
            }
        }
        let identities = state.withLock { $0.identities }
        return ChangesResponse(
            mailbox: unchanged(request.mailboxSince), email: unchanged(request.emailSince),
            thread: unchanged(request.threadSince), identities: request.includeIdentities ? identities : nil)
    }

    func fetch(_ request: FetchRequest) async throws -> FetchResponse {
        try check()
        return state.withLock { state in
            FetchResponse(
                mailboxes: state.mailboxes.filter { request.mailboxIds.contains($0.id) },
                emails: request.emailIds.compactMap { state.emails[$0] },
                missingEmailIds: request.emailIds.filter { state.emails[$0] == nil },
                threads: request.threadIds.map { thread in
                    ServerThread(
                        id: thread,
                        emailIds: state.emails.values.filter { $0.threadId == thread }.sorted { $0.receivedAt < $1.receivedAt }
                            .map(\.id))
                })
        }
    }

    func queryEmailIds(_ queries: [EmailListQuery]) async throws -> [[String]] {
        try check()
        return state.withLock { state in
            queries.map { query in
                let ids = state.emails.values.filter { $0.mailboxIds.contains(query.mailboxId) }
                    .sorted { ($0.receivedAt, $0.id) > ($1.receivedAt, $1.id) }.map(\.id)
                let start: Int
                if let anchor = query.anchor {
                    start = (ids.firstIndex(of: anchor) ?? -1) + query.anchorOffset
                } else {
                    start = query.position
                }
                return Array(ids.dropFirst(max(start, 0)).prefix(query.limit))
            }
        }
    }

    func update(emailId: String, _ change: EmailChange) async throws -> SetOutcome {
        while state.withLock({ $0.updatesHeld }) { try await Task.sleep(for: .milliseconds(2)) }
        try check()
        return state.withLock { state in
            state.updates.append((emailId, change))
            guard state.updateOutcome == .done else { return state.updateOutcome }
            switch change {
            case .keywords(let add, let remove):
                state.emails[emailId]?.keywords.formUnion(add)
                state.emails[emailId]?.keywords.subtract(remove)
            case .move(let target):
                state.emails[emailId]?.mailboxIds = [target]
            }
            return .done
        }
    }

    func destroy(emailId: String) async throws -> SetOutcome {
        try check()
        state.withLock {
            $0.destroyed.append(emailId)
            $0.emails[emailId] = nil
        }
        return .done
    }

    func createDraft(_ draft: EmailDraft, messageId: String, destroying: [String]) async throws -> CreateOutcome {
        try check()
        return state.withLock { state in
            state.drafts.append((draft, messageId, destroying))
            return state.createOutcome ?? .created(id: "srv\(state.drafts.count)")
        }
    }

    func submit(identityId: IdentityID, emailId: String) async throws -> CreateOutcome {
        try check()
        state.withLock { $0.submissions.append(emailId) }
        return .created(id: "sub1")
    }

    func lookupSend(messageId: String, draftEmailId: String?) async throws -> SendLookup {
        try check()
        return SendLookup(draftExists: draftEmailId.map { _ in true }, messages: [], submittedEmailIds: [])
    }

    func stateChanges(onFatalError: @escaping @Sendable (JMAPError) -> Void) -> AsyncStream<Void> {
        AsyncStream { _ in }
    }
}

final class FakeBackend: MailBackend, Sendable {
    private struct State {
        var details: [String: EmailDetail] = [:]
        var detailError: (any Error)?
        var searchResult: [EmailSummary] = []
        var searchError: (any Error)?
        var uploadError: (any Error)?
        var detailCalls = 0
        var uploads: [String] = []
        var filters: [EmailFilter] = []
        var downloadData: [String: Data] = [:]
        var downloadError: (any Error)?
        var downloads: [String] = []
        var folderError: (any Error)?
        var folderCalls: [String] = []
        var detailHeld = false
        var detailWaiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    var detailCalls: Int { state.withLock { $0.detailCalls } }
    var uploads: [String] { state.withLock { $0.uploads } }
    var filters: [EmailFilter] { state.withLock { $0.filters } }
    /// Encoded blob ids, in the order they were downloaded.
    var downloads: [String] { state.withLock { $0.downloads } }
    /// `create <name> in <mailbox>`, `rename <id>=<name>,…` (sorted) and `delete <id>`.
    var folderCalls: [String] { state.withLock { $0.folderCalls } }

    func setDownload(_ blob: BlobRef, data: Data) { state.withLock { $0.downloadData[blob.encoded] = data } }
    func setDownloadError(_ error: (any Error)?) { state.withLock { $0.downloadError = error } }
    func setFolderError(_ error: (any Error)?) { state.withLock { $0.folderError = error } }

    func downloadAttachment(blobId: BlobRef, name: String, type: String, to destination: URL) async throws {
        let (data, error) = state.withLock { state -> (Data?, (any Error)?) in
            state.downloads.append(blobId.encoded)
            return (state.downloadData[blobId.encoded], state.downloadError)
        }
        if let error { throw error }
        guard let data else { throw LoadFailure.notFound }
        try data.write(to: destination)
    }

    func createFolder(name: String, in mailboxId: String) async throws -> String {
        let error = state.withLock { state -> (any Error)? in
            state.folderCalls.append("create \(name) in \(mailboxId)")
            return state.folderError
        }
        if let error { throw error }
        return "\(mailboxId)~f~new"
    }

    func renameFolders(_ names: [String: String]) async throws {
        let error = state.withLock { state -> (any Error)? in
            state.folderCalls.append("rename " + names.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ","))
            return state.folderError
        }
        if let error { throw error }
    }

    func deleteFolder(id: String) async throws {
        let error = state.withLock { state -> (any Error)? in
            state.folderCalls.append("delete \(id)")
            return state.folderError
        }
        if let error { throw error }
    }

    func setDetail(_ detail: EmailDetail) { state.withLock { $0.details[detail.id] = detail } }
    func setDetailError(_ error: (any Error)?) { state.withLock { $0.detailError = error } }
    /// Makes `detail(emailId:)` wait until ``releaseDetail()``, to act while a message is still loading.
    func holdDetail() { state.withLock { $0.detailHeld = true } }
    func releaseDetail() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.detailHeld = false
            defer { state.detailWaiters = [] }
            return state.detailWaiters
        }
        waiters.forEach { $0.resume() }
    }
    func setSearch(_ result: [EmailSummary], error: (any Error)? = nil) {
        state.withLock {
            $0.searchResult = result
            $0.searchError = error
        }
    }
    func setUploadError(_ error: (any Error)?) { state.withLock { $0.uploadError = error } }

    func detail(emailId: String) async throws -> EmailDetail {
        await withCheckedContinuation { continuation in
            let held = state.withLock { state -> Bool in
                state.detailCalls += 1
                guard state.detailHeld else { return false }
                state.detailWaiters.append(continuation)
                return true
            }
            if !held { continuation.resume() }
        }
        let (detail, error) = state.withLock { state -> (EmailDetail?, (any Error)?) in
            (state.details[emailId], state.detailError)
        }
        if let error { throw error }
        guard let detail else { throw LoadFailure.notFound }
        return detail
    }

    func search(filter: EmailFilter, limit: Int) async throws -> [EmailSummary] {
        let (result, error) = state.withLock { state -> ([EmailSummary], (any Error)?) in
            state.filters.append(filter)
            return (state.searchResult, state.searchError)
        }
        if let error { throw error }
        return result
    }

    func upload(_ data: Data, type: String, name: String) async throws -> BlobRef {
        let error = state.withLock { state -> (any Error)? in
            state.uploads.append(name)
            return state.uploadError
        }
        if let error { throw error }
        return BlobRef(kind: .upload, id: "up-\(name)")
    }
}

final class Counter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
}

final class TestClock: Sendable {
    private let current = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
    var now: Date { current.withLock { $0 } }
    var closure: @Sendable () -> Date { { [self] in now } }
}

/// A sleep that only ends when the task is cancelled, so timers never fire unless a test asks for it.
let neverSleep: @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(86_400)) }

/// A sleep that returns at once.
let instantSleep: @Sendable (Duration) async throws -> Void = { _ in }

// MARK: Data

let rootId = "mb1"
let inboxId = "mb1~inbox"
let draftsId = "mb1~drafts"
let sentId = "mb1~sent"
let archiveId = "mb1~archive"
let junkId = "mb1~junk"
let trashId = "mb1~trash"
let folderId = "mb1~f~projects"
let sharedInbox = "mb2~inbox"
let sharedRoot = "mb2"

func rights(readOnly: Bool = false, maySubmit: Bool = true) -> MailboxRights {
    MailboxRights(
        mayReadItems: true, mayAddItems: !readOnly, mayRemoveItems: !readOnly, maySetSeen: !readOnly,
        maySetKeywords: !readOnly, mayCreateChild: !readOnly, mayRename: false, mayDelete: false, maySubmit: maySubmit)
}

func mailbox(
    _ id: String, name: String? = nil, role: SystemRole? = nil, parent: String? = rootId, unread: Int = 0, total: Int = 0,
    readOnly: Bool = false
) -> Mailbox {
    Mailbox(
        id: id, name: name ?? id, parentId: id == rootId || id == sharedRoot ? nil : parent, role: role, sortOrder: 0,
        totalEmails: total, unreadEmails: unread, myRights: rights(readOnly: readOnly, maySubmit: !readOnly))
}

let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

func email(
    _ id: String, in mailboxId: String = inboxId, at seconds: Double, keywords: Set<Keyword> = [], subject: String? = nil,
    from: String? = nil, to: String = "jure@example.com", hasAttachment: Bool = false
) -> EmailSummary {
    EmailSummary(
        id: id, threadId: "t-\(id)", mailboxIds: [mailboxId], keywords: keywords,
        from: [EmailAddress(name: "Sender \(id)", email: from ?? "\(id)@example.com")], to: [EmailAddress(email: to)],
        subject: subject ?? "Subject \(id)", receivedAt: baseDate.addingTimeInterval(seconds), preview: "Preview \(id)",
        hasAttachment: hasAttachment)
}

let jureAddress = "jure@example.com"
let jureIdentity = Identity(
    id: IdentityID(mailboxId: rootId, address: jureAddress), name: "Jure", email: jureAddress, textSignature: "Jure",
    htmlSignature: "<b>Jure</b>")
let sharedIdentity = Identity(
    id: IdentityID(mailboxId: sharedRoot, address: "team@example.com"), name: "Team", email: "team@example.com")

func profileJSON(
    keyKind: String = "device", scopes: [String] = ["jmap", "mail:extras", "settings", "contacts", "drive"],
    role: String = "user", driveEnabled: Bool = true, sharedPermission: String = "read_only", maxMb: Int = 25,
    thresholdBytes: Int = 3_000_000
) -> String {
    let scopeList = scopes.map { "\"\($0)\"" }.joined(separator: ",")
    return """
        {"id":"u1","email":"\(jureAddress)","name":"Jure","role":"\(role)","isPrimaryAdmin":\(role == "admin"),
         "canManageUsers":\(role == "admin"),"canManageDomains":false,"driveEnabled":\(driveEnabled),
         "requireSecondFactor":false,"totpEnabled":false,"timeZone":null,"scopes":[\(scopeList)],"keyKind":"\(keyKind)",
         "attachmentPolicy":{"maxMb":\(maxMb),"cloudThresholdBytes":\(thresholdBytes)},
         "mailboxes":[{"id":"mb1","address":"\(jureAddress)","displayName":null,"type":"personal","permission":"full_access","isPrimary":true},
                      {"id":"mb2","address":"team@example.com","displayName":"Team","type":"shared","permission":"\(sharedPermission)","isPrimary":false}]}
        """
}

func credential(kind: KeyKind = .device, scopes: Set<String> = ["jmap"]) -> AccountCredential {
    AccountCredential(
        key: "ep_test_key", keyId: kind == .device ? "key_1" : nil, keyKind: kind, email: jureAddress, scopes: scopes,
        sessionURL: URL(string: "https://mail.example.test/jmap/session")!)
}

// MARK: Fixture

/// One account around an in-memory store and fakes. Not started: tests call what they need.
@MainActor
struct Fixture {
    let session: AccountSession
    let store: AccountStore
    let service: FakeMailService
    let backend: FakeBackend
    let http: FakeHTTP
    let permissions: PermissionBook
    let clock: TestClock

    nonisolated static func services(
        store: AccountStore, service: FakeMailService, backend: FakeBackend, http: FakeHTTP, permissions: PermissionBook,
        clock: TestClock, undoDelay: Duration = .zero
    ) -> AccountServices {
        let engine = SyncEngine(store: store, service: service, sleep: neverSleep, now: clock.closure)
        let outbox = OutboxProcessor(
            store: store, service: service, reconciler: engine, configuration: OutboxConfiguration(undoDelay: undoDelay),
            permissions: permissions, sleep: neverSleep, now: clock.closure)
        let api = ServerAPIClient(
            baseURL: URL(string: "https://mail.example.test")!, credential: Credential(bearerKey: "ep_test_key"), http: http)
        return AccountServices(
            store: store, engine: engine, outbox: outbox, backend: backend, api: api, http: http, permissions: permissions)
    }

    /// `profile` nil leaves `GET /api/v1/me` unanswered (404). With a profile the session fetches it.
    static func make(
        keyKind: KeyKind = .device, scopes: Set<String> = ["jmap", "mail:extras", "settings", "contacts", "drive"],
        profile: String? = nil, seeded: Bool = true, undoDelay: Duration = .zero
    ) async throws -> Fixture {
        let store = try AccountStore.inMemory()
        let service = FakeMailService()
        let backend = FakeBackend()
        let http = FakeHTTP()
        let permissions = PermissionBook()
        let clock = TestClock()
        let account = Account(
            id: AccountID(rawValue: "u1"), serverURL: URL(string: "https://mail.example.test")!, email: jureAddress,
            displayName: "Jure", keyKind: keyKind, scopes: scopes)
        let session = AccountSession(
            account: account, credential: credential(kind: keyKind, scopes: scopes),
            services: services(
                store: store, service: service, backend: backend, http: http, permissions: permissions, clock: clock,
                undoDelay: undoDelay))
        if seeded {
            try await store.upsertMailboxes([
                mailbox(rootId, name: "jure@example.com"), mailbox(inboxId, role: .inbox, unread: 2, total: 5),
                mailbox(draftsId, role: .drafts, total: 1), mailbox(sentId, role: .sent), mailbox(archiveId, role: .archive),
                mailbox(junkId, role: .junk), mailbox(trashId, role: .trash),
                mailbox(folderId, name: "Projects/2024", unread: 1), mailbox("mb1~f~top", name: "Projects"),
                mailbox(sharedRoot, name: "team@example.com", readOnly: true), mailbox(sharedInbox, role: .inbox, unread: 3, readOnly: true),
                mailbox("mb2~drafts", role: .drafts, readOnly: true),
            ])
            try await store.upsertIdentities([jureIdentity, sharedIdentity])
        }
        if let profile {
            http.json("GET", "/api/v1/me", profile)
            await session.refreshProfile()
        }
        return Fixture(
            session: session, store: store, service: service, backend: backend, http: http, permissions: permissions,
            clock: clock)
    }
}

extension Fixture {
    /// Copies the seeded cache to the fake server, so a sync pass changes nothing.
    func copyCacheToServer() async throws {
        let mailboxes = try await store.mailboxes()
        var emails: [EmailSummary] = []
        for mailbox in mailboxes { emails += try await store.emails(inMailbox: mailbox.id, limit: 10_000) }
        service.load(mailboxes: mailboxes, identities: try await store.identities(), emails: emails)
    }

    /// Copies the cache to the server, starts the session and waits for its first sync result.
    func runSession() async throws {
        try await copyCacheToServer()
        await session.start()
        _ = try await eventually { session.syncStatus != .idle && session.syncStatus != .syncing }
    }
}

/// Waits until `condition` holds (polling briefly); fails after about two seconds.
@MainActor
func eventually(_ condition: @MainActor () async throws -> Bool) async throws -> Bool {
    for _ in 0..<400 {
        if try await condition() { return true }
        try await Task.sleep(for: .milliseconds(5))
    }
    return try await condition()
}

/// All conditions of a filter tree with whether they sit below a `not`.
func conditions(of filter: EmailFilter, negated: Bool = false) -> [(condition: EmailFilterCondition, negated: Bool)] {
    switch filter {
    case .condition(let condition): [(condition, negated)]
    case .and(let children), .or(let children): children.flatMap { conditions(of: $0, negated: negated) }
    case .not(let child): conditions(of: child, negated: !negated)
    }
}
