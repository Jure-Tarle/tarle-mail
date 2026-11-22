import Foundation
import Synchronization
import TMJMAP
import TMModel
import TMNetworking
@testable import TMSync

/// An in-memory Tarle Mail server behind the ``MailService`` seam. It models what the sync and the outbox rely on:
/// a change log with one sequence for all types (`s<seq>`), threads derived from emails, mailbox counts, drafts that
/// only live in Drafts, a submission that deletes its draft and files a new message in Sent, and a JSON draft
/// create that keeps no client Message-ID (unless `recordsClientMessageId` is set).
final class FakeMailServer: MailService, Sendable {
    enum Kind: String, Sendable { case mailbox, email, thread }
    enum Op: Sendable { case created, updated, destroyed }

    struct Change: Sendable {
        var seq: Int
        var kind: Kind
        var id: String
        var op: Op
    }

    /// An injected failure for the next call of an operation. `.afterApplying` performs the call first, as when the
    /// response is lost on the way back.
    enum Fault: Sendable {
        case failing(JMAPError)
        case afterApplying(JMAPError)
    }

    struct Submission: Sendable, Equatable {
        var id: String
        var identityId: IdentityID
        var draftEmailId: String
        var sentEmailId: String
    }

    struct ServerData: Sendable {
        var seq = 1
        var floor = 0
        var forcedCannotCalculate: Set<Kind> = []
        var mailboxes: [String: Mailbox] = [:]
        var emails: [String: EmailSummary] = [:]
        var identities: [Identity] = []
        var log: [Change] = []
        var readOnlyMailboxes: Set<String> = []
        var recordsClientMessageId = false
        var clientMessageIds: [String: String] = [:]
        var submissions: [Submission] = []
        var nextId = 1
        var faults: [String: [Fault]] = [:]
        var offline = false
        var unauthorized = false
        var calls: [String] = []
        var eventSources: [AsyncStream<Void>.Continuation] = []
        var fatalHandlers: [@Sendable (JMAPError) -> Void] = []
    }

    let data = Mutex(ServerData())

    // MARK: Test controls

    var state: String { data.withLock { "s\($0.seq)" } }

    func calls(_ name: String) -> Int {
        data.withLock { $0.calls.filter { $0 == name }.count }
    }

    var allCalls: [String] { data.withLock { $0.calls } }

    var submissions: [Submission] { data.withLock { $0.submissions } }

    func email(_ id: String) -> EmailSummary? { data.withLock { $0.emails[id] } }

    var emails: [EmailSummary] { data.withLock { Array($0.emails.values) } }

    var mailboxList: [Mailbox] { data.withLock { $0.mailboxes.values.sorted { $0.id < $1.id } } }

    func setOffline(_ offline: Bool) { data.withLock { $0.offline = offline } }

    func setUnauthorized(_ unauthorized: Bool) { data.withLock { $0.unauthorized = unauthorized } }

    func setReadOnly(_ mailboxId: String, _ readOnly: Bool = true) {
        data.withLock {
            if readOnly { $0.readOnlyMailboxes.insert(mailboxId) } else { $0.readOnlyMailboxes.remove(mailboxId) }
        }
    }

    func setRecordsClientMessageId(_ value: Bool) { data.withLock { $0.recordsClientMessageId = value } }

    func inject(_ fault: Fault, into operation: String) {
        data.withLock { $0.faults[operation, default: []].append(fault) }
    }

    /// Forgets the change log: every older state answers `cannotCalculateChanges`.
    func dropChangeLog() {
        data.withLock {
            $0.floor = $0.seq
            $0.log.removeAll()
        }
    }

    func forceCannotCalculate(_ kinds: Set<Kind>) { data.withLock { $0.forcedCannotCalculate = kinds } }

    /// Pushes a state change through every open event source.
    func pushStateChange() {
        for continuation in data.withLock({ $0.eventSources }) { continuation.yield() }
    }

    /// Ends the event sources with an error, as a revoked key does.
    func failEventSources(_ error: JMAPError) {
        let (sources, handlers) = data.withLock { ($0.eventSources, $0.fatalHandlers) }
        for handler in handlers { handler(error) }
        for source in sources { source.finish() }
    }

    // MARK: Server-side changes (another device, incoming mail)

    func addMailbox(_ mailbox: Mailbox) {
        data.withLock { data in
            data.seq += 1
            data.mailboxes[mailbox.id] = mailbox
            data.log.append(Change(seq: data.seq, kind: .mailbox, id: mailbox.id, op: .created))
            Self.recount(&data, [mailbox.id])
        }
    }

    func renameMailbox(_ id: String, to name: String) {
        data.withLock { data in
            guard data.mailboxes[id] != nil else { return }
            data.seq += 1
            data.mailboxes[id]?.name = name
            data.log.append(Change(seq: data.seq, kind: .mailbox, id: id, op: .updated))
        }
    }

    /// Like the server's folder delete with `onDestroyRemoveEmails`: its mail goes to the Trash of the mailbox.
    func removeMailbox(_ id: String) {
        data.withLock { data in
            guard data.mailboxes.removeValue(forKey: id) != nil else { return }
            data.seq += 1
            data.log.append(Change(seq: data.seq, kind: .mailbox, id: id, op: .destroyed))
            let owner = MailboxRef(encoded: id)?.ownerMailboxId ?? id
            for email in data.emails.values where email.mailboxIds.contains(id) {
                var moved = email
                moved.mailboxIds = [MailboxRef.role(mailboxId: owner, role: .trash).encoded]
                Self.write(&data, moved)
            }
        }
    }

    func addEmail(_ email: EmailSummary) {
        data.withLock { Self.write(&$0, email) }
    }

    func updateEmail(_ id: String, _ change: (inout EmailSummary) -> Void) {
        data.withLock { data in
            guard var email = data.emails[id] else { return }
            change(&email)
            Self.write(&data, email)
        }
    }

    func removeEmail(_ id: String) {
        data.withLock { Self.remove(&$0, id) }
    }

    func setIdentities(_ identities: [Identity]) {
        data.withLock { $0.identities = identities }
    }

    // MARK: Change log bookkeeping

    /// Like RFC 8621, a thread changes only when its email list does, not when a member's keywords change.
    private static func write(_ data: inout ServerData, _ email: EmailSummary) {
        let old = data.emails[email.id]
        let threads = old == nil || old?.threadId != email.threadId ? Set([email.threadId, old?.threadId].compactMap { $0 }) : []
        let sizes = Dictionary(uniqueKeysWithValues: threads.map { ($0, threadSize(data, $0)) })
        data.seq += 1
        data.emails[email.id] = email
        data.log.append(Change(seq: data.seq, kind: .email, id: email.id, op: old == nil ? .created : .updated))
        for thread in threads.sorted() { logThread(&data, thread, sizeBefore: sizes[thread] ?? 0) }
        recount(&data, Array((old?.mailboxIds ?? []).union(email.mailboxIds)))
    }

    private static func remove(_ data: inout ServerData, _ id: String) {
        guard let old = data.emails[id] else { return }
        let size = threadSize(data, old.threadId)
        data.emails[id] = nil
        data.seq += 1
        data.log.append(Change(seq: data.seq, kind: .email, id: id, op: .destroyed))
        logThread(&data, old.threadId, sizeBefore: size)
        recount(&data, Array(old.mailboxIds))
    }

    private static func threadSize(_ data: ServerData, _ threadId: String) -> Int {
        data.emails.values.filter { $0.threadId == threadId }.count
    }

    private static func logThread(_ data: inout ServerData, _ threadId: String, sizeBefore: Int) {
        let size = threadSize(data, threadId)
        let op: Op = size == 0 ? .destroyed : sizeBefore == 0 ? .created : .updated
        data.log.append(Change(seq: data.seq, kind: .thread, id: threadId, op: op))
    }

    /// Mailbox counts change with their mail, and so does the Mailbox state.
    private static func recount(_ data: inout ServerData, _ mailboxIds: [String]) {
        for id in Set(mailboxIds) {
            guard var mailbox = data.mailboxes[id] else { continue }
            let members = data.emails.values.filter { $0.mailboxIds.contains(id) }
            let total = members.count
            let unread = members.filter { !$0.keywords.contains(.seen) }.count
            guard mailbox.totalEmails != total || mailbox.unreadEmails != unread else { continue }
            mailbox.totalEmails = total
            mailbox.unreadEmails = unread
            data.mailboxes[id] = mailbox
            data.log.append(Change(seq: data.seq, kind: .mailbox, id: id, op: .updated))
        }
    }

    static func thread(_ data: ServerData, _ threadId: String) -> ServerThread? {
        let members = data.emails.values.filter { $0.threadId == threadId }
            .sorted { ($0.receivedAt, $0.id) < ($1.receivedAt, $1.id) }
        return members.isEmpty ? nil : ServerThread(id: threadId, emailIds: members.map(\.id))
    }

    /// The thread summary the server data implies.
    func expectedThread(_ threadId: String) -> ThreadSummary? {
        data.withLock { data in
            Self.thread(data, threadId).flatMap { ThreadSummary.make($0, emails: data.emails) }
        }
    }

    /// The newest `limit` email ids of a mailbox, as `Email/query` sorts them.
    func topPage(_ mailboxId: String, limit: Int) -> [String] {
        data.withLock { Self.ordered($0, mailboxId).prefix(limit).map { $0 } }
    }

    private static func ordered(_ data: ServerData, _ mailboxId: String) -> [String] {
        data.emails.values.filter { $0.mailboxIds.contains(mailboxId) }
            .sorted { ($0.receivedAt, $0.id) > ($1.receivedAt, $1.id) }.map(\.id)
    }

    // MARK: Calls

    /// Records the call and applies offline, 401 and injected faults. Returns the fault to throw after applying.
    private func enter(_ name: String) throws -> JMAPError? {
        try data.withLock { data in
            data.calls.append(name)
            if data.unauthorized { throw JMAPError.http(.unauthorized(body: Data())) }
            if data.offline { throw JMAPError.http(.transport(.notConnectedToInternet)) }
            guard var queue = data.faults[name], !queue.isEmpty else { return nil }
            let fault = queue.removeFirst()
            data.faults[name] = queue
            switch fault {
            case .failing(let error): throw error
            case .afterApplying(let error): return error
            }
        }
    }

    private func call<T>(_ name: String, _ body: (inout ServerData) throws -> T) throws -> T {
        let lost = try enter(name)
        let result = try data.withLock { try body(&$0) }
        if let lost { throw lost }
        return result
    }

    func snapshot() async throws -> ServerSnapshot {
        try call("snapshot") { data in
            ServerSnapshot(
                mailboxes: data.mailboxes.values.sorted { $0.id < $1.id }, mailboxState: "s\(data.seq)",
                identities: data.identities, emailState: "s\(data.seq)", threadState: "s\(data.seq)"
            )
        }
    }

    func changes(_ request: ChangesRequest) async throws -> ChangesResponse {
        try call("changes") { data in
            ChangesResponse(
                mailbox: request.mailboxSince.map { Self.changes(data, .mailbox, since: $0, max: request.maxChanges) },
                email: request.emailSince.map { Self.changes(data, .email, since: $0, max: request.maxChanges) },
                thread: request.threadSince.map { Self.changes(data, .thread, since: $0, max: request.maxChanges) },
                identities: request.includeIdentities ? data.identities : nil
            )
        }
    }

    private static func changes(_ data: ServerData, _ kind: Kind, since: String, max: Int) -> ChangeResult {
        guard !data.forcedCannotCalculate.contains(kind), since.hasPrefix("s"), let seq = Int(since.dropFirst()),
              seq >= data.floor, seq <= data.seq
        else { return .cannotCalculateChanges }
        let entries = data.log.filter { $0.kind == kind && $0.seq > seq }
        // Pages end at a sequence boundary so a state never splits.
        var cut: [Change] = []
        for entry in entries {
            if cut.count >= max, let last = cut.last, entry.seq != last.seq { break }
            cut.append(entry)
        }
        let hasMore = cut.count < entries.count
        let newSeq = hasMore ? (cut.last?.seq ?? seq) : data.seq
        var created: [String] = []
        var updated: [String] = []
        var destroyed: [String] = []
        for id in Set(cut.map(\.id)).sorted() {
            let ops = cut.filter { $0.id == id }.map(\.op)
            if ops.last == .destroyed {
                destroyed.append(id)
            } else if ops.first == .created {
                created.append(id)
            } else {
                updated.append(id)
            }
        }
        return .changes(
            ChangeSet(
                oldState: since, newState: "s\(newSeq)", hasMoreChanges: hasMore,
                created: created, updated: updated, destroyed: destroyed
            )
        )
    }

    func fetch(_ request: FetchRequest) async throws -> FetchResponse {
        try call("fetch") { data in
            FetchResponse(
                mailboxes: request.mailboxIds.compactMap { data.mailboxes[$0] },
                missingMailboxIds: request.mailboxIds.filter { data.mailboxes[$0] == nil },
                emails: request.emailIds.compactMap { data.emails[$0] },
                missingEmailIds: request.emailIds.filter { data.emails[$0] == nil },
                threads: request.threadIds.compactMap { Self.thread(data, $0) },
                missingThreadIds: request.threadIds.filter { Self.thread(data, $0) == nil }
            )
        }
    }

    func queryEmailIds(_ queries: [EmailListQuery]) async throws -> [[String]] {
        try call("query") { data in
            try queries.map { query in
                let ordered = Self.ordered(data, query.mailboxId)
                var start = query.position
                if let anchor = query.anchor {
                    guard let index = ordered.firstIndex(of: anchor) else {
                        throw JMAPError.method(JMAPMethodError(type: .anchorNotFound, callId: "c1"))
                    }
                    start = index + query.anchorOffset
                }
                guard start < ordered.count else { return [] }
                return Array(ordered[max(start, 0)..<min(start + query.limit, ordered.count)])
            }
        }
    }

    func update(emailId: String, _ change: EmailChange) async throws -> SetOutcome {
        try call("update") { data in
            guard var email = data.emails[emailId] else { return .rejected(SetRejection(type: "notFound")) }
            guard !email.mailboxIds.contains(where: { Self.isReadOnly(data, $0) }) else {
                return .rejected(SetRejection(type: "forbidden"))
            }
            switch change {
            case .keywords(let add, let remove):
                email.keywords.formUnion(add)
                email.keywords.subtract(remove)
            case .move(let to):
                email.mailboxIds = [to]
            }
            Self.write(&data, email)
            return .done
        }
    }

    func destroy(emailId: String) async throws -> SetOutcome {
        try call("destroy") { data in
            guard var email = data.emails[emailId] else { return .rejected(SetRejection(type: "notFound")) }
            guard !email.mailboxIds.contains(where: { Self.isReadOnly(data, $0) }) else {
                return .rejected(SetRejection(type: "forbidden"))
            }
            let refs = email.mailboxIds.compactMap(MailboxRef.init(encoded:))
            let permanent = refs.contains {
                if case .role(_, let role) = $0 { return role == .trash || role == .drafts }
                return false
            }
            if permanent {
                Self.remove(&data, emailId)
            } else {
                let owner = refs.first?.ownerMailboxId ?? ""
                email.mailboxIds = [MailboxRef.role(mailboxId: owner, role: .trash).encoded]
                Self.write(&data, email)
            }
            return .done
        }
    }

    func createDraft(_ draft: EmailDraft, messageId: String, destroying: [String]) async throws -> CreateOutcome {
        try call("createDraft") { data in
            let owner = draft.mailbox.ownerMailboxId
            guard !Self.isReadOnly(data, owner) else {
                return .rejected(SetRejection(type: "forbidden", description: "Cannot send from that address"))
            }
            let id = "draft\(data.nextId)"
            data.nextId += 1
            let email = EmailSummary(
                id: id, threadId: "thread-\(id)", mailboxIds: [draft.mailbox.encoded], keywords: [.draft, .seen],
                from: [draft.from], to: draft.to, subject: draft.subject, receivedAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(data.nextId)),
                preview: draft.textBody ?? ""
            )
            Self.write(&data, email)
            if data.recordsClientMessageId { data.clientMessageIds[id] = messageId }
            for old in destroying where data.emails[old]?.keywords.contains(.draft) == true {
                Self.remove(&data, old)
            }
            return .created(id: id)
        }
    }

    func submit(identityId: IdentityID, emailId: String) async throws -> CreateOutcome {
        try call("submit") { data in
            guard !Self.isReadOnly(data, identityId.mailboxId) else {
                return .rejected(SetRejection(type: "invalidProperties", description: "identityId"))
            }
            guard let draft = data.emails[emailId], draft.keywords.contains(.draft) else {
                return .rejected(SetRejection(type: "invalidProperties", description: "Not a draft of this account"))
            }
            Self.remove(&data, emailId)
            let sentId = "sent\(data.nextId)"
            data.nextId += 1
            var sent = draft
            sent.id = sentId
            sent.threadId = "thread-\(sentId)"
            sent.keywords = [.seen]
            sent.mailboxIds = [MailboxRef.role(mailboxId: identityId.mailboxId, role: .sent).encoded]
            Self.write(&data, sent)
            data.submissions.append(Submission(id: sentId, identityId: identityId, draftEmailId: emailId, sentEmailId: sentId))
            return .created(id: sentId)
        }
    }

    func lookupSend(messageId: String, draftEmailId: String?) async throws -> SendLookup {
        try call("lookup") { data in
            SendLookup(
                draftExists: draftEmailId.map { data.emails[$0] != nil },
                messages: data.clientMessageIds.filter { $0.value == messageId }.compactMap { data.emails[$0.key] },
                // Like the server: EmailSubmission/query lists nothing.
                submittedEmailIds: []
            )
        }
    }

    func stateChanges(onFatalError: @escaping @Sendable (JMAPError) -> Void) -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        data.withLock {
            $0.eventSources.append(continuation)
            $0.fatalHandlers.append(onFatalError)
        }
        return stream
    }

    private static func isReadOnly(_ data: ServerData, _ mailboxId: String) -> Bool {
        let owner = MailboxRef(encoded: mailboxId)?.ownerMailboxId ?? mailboxId
        return data.readOnlyMailboxes.contains(owner)
    }
}
