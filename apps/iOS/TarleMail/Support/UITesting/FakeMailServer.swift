#if DEBUG
import Foundation
import Synchronization
import TMFeatures
import TMJMAP
import TMModel
import TMSync

/// The mail of the fake account, in memory: what the sync engine reads from `MailService` and the reader from
/// `MailBackend`. Changes bump a version, and `*/changes` reports what changed since a version.
final class FakeMailData: Sendable {
    static let personal = "mb-personal"
    static let shared = "mb-shared"
    /// A user folder of the personal mailbox, for moving mail into.
    static let projects = MailboxRef.folder(mailboxId: personal, folderId: "projects").encoded

    struct Message {
        var summary: EmailSummary
        var text: String?
        var html: String?
        var changedAt: Int
        var attachments: [Attachment] = []
    }

    struct State {
        var version = 1
        var messages: [String: Message] = [:]
        var destroyed: [(version: Int, id: String)] = []
        /// `Message-ID` of what the fake server created (drafts and sent mail), by email id.
        var messageIds: [String: String] = [:]
        var created = 0
    }

    private let state = Mutex(State())
    private let offline = Mutex(false)
    /// `-uiLongIdentity` adds a second sender with a long name and address, for the layout of the composer's From row.
    private let longIdentity: Bool
    private let connections = Mutex(0)

    /// `-uiAttachmentMail` adds an invoice `e7` with four attachments to the inbox, for the tests of Save to Drive: the
    /// invoice saves, the archive is refused with 413 (quota), `gone` answers 404 and `offline` fails like a lost connection.
    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        longIdentity = arguments.contains("-uiTesting") && arguments.contains("-uiLongIdentity")
        let now = Date()
        func hours(_ value: Double) -> Date { now.addingTimeInterval(-value * 3600) }
        let grace = EmailAddress(name: "Grace Hopper", email: "grace@example.com")
        let linus = EmailAddress(name: "Linus Torvalds", email: "linus@example.com")
        let ada = EmailAddress(name: "Ada Lovelace", email: "ada@example.com")
        let desk = EmailAddress(name: "Support Desk", email: "desk@example.net")
        let inbox = Self.inbox(Self.personal)
        func make(
            _ id: String, thread: String, in mailbox: String, from: EmailAddress, to: EmailAddress, subject: String, preview: String,
            hoursAgo: Double, seen: Bool, text: String? = nil, html: String? = nil
        ) -> Message {
            Message(
                summary: EmailSummary(
                    id: id, threadId: thread, mailboxIds: [mailbox], keywords: seen ? [.seen] : [], from: [from], to: [to],
                    subject: subject, receivedAt: hours(hoursAgo), preview: preview),
                text: text, html: html, changedAt: 0)
        }
        let messages = [
            make(
                "e1", thread: "t1", in: inbox, from: grace, to: ada, subject: "Welcome to Tarle Mail",
                preview: "Hello Ada, here is your overview.", hoursAgo: 1, seen: false,
                html: """
                    <p>Hello Ada, this is the reader test message.</p>\
                    <p><a href="https://example.com/news">Read more</a> or <a href="tel:+4930123456">call us</a>.</p>\
                    <img src="https://images.example.com/hero.png" width="40" height="40" alt="Hero">
                    """),
            make(
                "e2", thread: "t2", in: inbox, from: linus, to: ada, subject: "Kernel patch review",
                preview: "Could you look at the patch before Friday?", hoursAgo: 5, seen: true,
                text: "Could you look at the patch before Friday?"),
            make(
                "e3", thread: "t3", in: Self.inbox(Self.shared), from: desk, to: EmailAddress(email: "team@example.com"),
                subject: "Shared mailbox ticket", preview: "A customer asks about an invoice.", hoursAgo: 2, seen: false,
                text: "A customer asks about an invoice."),
            make(
                "e4", thread: "t4", in: inbox, from: grace, to: ada, subject: "Project plan", preview: "The plan is attached below.",
                hoursAgo: 26, seen: true, text: "The plan is attached below."),
            make(
                "e5", thread: "t4", in: inbox, from: linus, to: ada, subject: "Re: Project plan",
                preview: "Looks good to me, ship it.", hoursAgo: 3, seen: false, text: "Looks good to me, ship it."),
            make(
                "e6", thread: "t6", in: Self.role(Self.personal, .sent), from: ada, to: grace, subject: "Sent hello",
                preview: "Hello Grace.", hoursAgo: 8, seen: true, text: "Hello Grace."),
        ]
        state.withLock { state in
            for message in messages { state.messages[message.summary.id] = message }
        }
        if arguments.contains("-uiTesting"), arguments.contains("-uiAttachmentMail") {
            deliver(
                id: "e7", from: grace, subject: "Invoice November", preview: "The invoice and two more files are attached.",
                attachments: [
                    Attachment(blobId: BlobRef(kind: .attachment, id: "inv-1"), name: "invoice-2026-11.pdf", type: "application/pdf", size: 48_000),
                    Attachment(blobId: BlobRef(kind: .attachment, id: "quota-1"), name: "archive.zip", type: "application/zip", size: 2_000),
                    Attachment(blobId: BlobRef(kind: .attachment, id: "gone-1"), name: "removed.txt", type: "text/plain", size: 100),
                    Attachment(blobId: BlobRef(kind: .attachment, id: "offline-1"), name: "offline.txt", type: "text/plain", size: 100),
                ])
        }
    }

    static func role(_ owner: String, _ role: SystemRole) -> String { MailboxRef.role(mailboxId: owner, role: role).encoded }
    static func inbox(_ owner: String) -> String { role(owner, .inbox) }

    /// Event-source connections that are open: the live updates of the sync engine.
    var liveConnections: Int { connections.withLock { $0 } }

    func connectionOpened() {
        connections.withLock { $0 += 1 }
    }

    func connectionClosed() {
        connections.withLock { $0 -= 1 }
    }

    func setOffline(_ value: Bool) {
        offline.withLock { $0 = value }
    }

    /// Throws what a real client throws without a connection.
    func checkOnline() throws {
        if offline.withLock({ $0 }) { throw URLError(.notConnectedToInternet) }
    }

    /// Mail that arrives: an unread message in the inbox of `owner`.
    @discardableResult
    func deliver(
        id: String, from: EmailAddress, subject: String, preview: String = "", owner: String = FakeMailData.personal,
        attachments: [Attachment] = []
    ) -> Bool {
        state.withLock { state in
            guard state.messages[id] == nil else { return false }
            state.version += 1
            let summary = EmailSummary(
                id: id, threadId: "t-\(id)", mailboxIds: [Self.inbox(owner)], keywords: [], from: [from],
                to: [EmailAddress(name: "Ada Lovelace", email: "ada@example.com")], subject: subject,
                receivedAt: Date().addingTimeInterval(60), preview: preview, hasAttachment: !attachments.isEmpty)
            state.messages[id] = Message(summary: summary, text: preview, html: nil, changedAt: state.version, attachments: attachments)
            return true
        }
    }

    var version: Int { state.withLock { $0.version } }
    var stateToken: String { "s\(version)" }

    func message(_ id: String) -> Message? { state.withLock { $0.messages[id] } }

    var allMessages: [Message] { state.withLock { Array($0.messages.values) } }

    func mutate(_ id: String, _ change: (inout EmailSummary) -> Void) -> Bool {
        state.withLock { state in
            guard var message = state.messages[id] else { return false }
            state.version += 1
            change(&message.summary)
            message.changedAt = state.version
            state.messages[id] = message
            return true
        }
    }

    func destroy(_ id: String) -> Bool {
        state.withLock { state in
            guard state.messages.removeValue(forKey: id) != nil else { return false }
            state.version += 1
            state.destroyed.append((state.version, id))
            return true
        }
    }

    /// Stores a draft the client created, like `Email/set` create, and removes the drafts it replaces.
    func createDraft(_ draft: EmailDraft, messageId: String, destroying: [String]) -> String {
        state.withLock { state in
            for id in destroying where state.messages.removeValue(forKey: id) != nil {
                state.version += 1
                state.destroyed.append((state.version, id))
            }
            state.created += 1
            state.version += 1
            let id = "d\(state.created)"
            let text = draft.textBody ?? ""
            let summary = EmailSummary(
                id: id, threadId: "td\(state.created)", mailboxIds: [draft.mailbox.encoded], keywords: [.draft, .seen],
                from: [draft.from], to: draft.to, subject: draft.subject, receivedAt: Date(),
                preview: String(text.prefix(120)), hasAttachment: !draft.attachments.isEmpty)
            state.messages[id] = Message(summary: summary, text: draft.textBody, html: draft.htmlBody, changedAt: state.version)
            state.messageIds[id] = messageId
            return id
        }
    }

    /// Sending: the draft leaves Drafts and shows up in Sent of its mailbox. A subject with `FAILSEND` is refused.
    func submit(_ emailId: String) -> Bool {
        state.withLock { state in
            guard var message = state.messages[emailId] else { return false }
            if message.summary.subject?.contains("FAILSEND") == true { return false }
            let owner = message.summary.mailboxIds.first.map { MailboxRef.owner(of: $0) } ?? Self.personal
            state.version += 1
            message.summary.mailboxIds = [Self.role(owner, .sent)]
            message.summary.keywords = [.seen]
            message.changedAt = state.version
            state.messages[emailId] = message
            return true
        }
    }

    func messages(withMessageID messageId: String) -> [EmailSummary] {
        state.withLock { state in
            state.messageIds.filter { $0.value == messageId }.compactMap { state.messages[$0.key]?.summary }
        }
    }

    func changes(since token: String) -> (updated: [String], destroyed: [String], threads: [String]) {
        let since = Int(token.dropFirst()) ?? 0
        return state.withLock { state in
            let changed = state.messages.values.filter { $0.changedAt > since }
            return (
                changed.map(\.summary.id).sorted(), state.destroyed.filter { $0.version > since }.map(\.id),
                Set(changed.map(\.summary.threadId)).sorted()
            )
        }
    }

    // MARK: Mailboxes

    func mailboxes() -> [Mailbox] {
        let messages = allMessages.map(\.summary)
        func count(_ id: String, unread: Bool) -> Int {
            messages.filter { $0.mailboxIds.contains(id) && (!unread || !$0.keywords.contains(.seen)) }.count
        }
        let full = MailboxRights(
            mayReadItems: true, mayAddItems: true, mayRemoveItems: true, maySetSeen: true, maySetKeywords: true,
            mayCreateChild: true, mayRename: true, mayDelete: true, maySubmit: true)
        let readOnly = MailboxRights(
            mayReadItems: true, mayAddItems: false, mayRemoveItems: false, maySetSeen: false, maySetKeywords: false,
            mayCreateChild: false, mayRename: false, mayDelete: false, maySubmit: false)
        var result: [Mailbox] = []
        for (owner, rights) in [(Self.personal, full), (Self.shared, readOnly)] {
            result.append(
                Mailbox(id: owner, name: owner, sortOrder: 0, totalEmails: 0, unreadEmails: 0, myRights: rights))
            if owner == Self.personal {
                result.append(
                    Mailbox(
                        id: Self.projects, name: "Projects", parentId: owner, role: nil, sortOrder: 20,
                        totalEmails: count(Self.projects, unread: false), unreadEmails: count(Self.projects, unread: true),
                        myRights: rights))
            }
            for (index, role) in SystemRole.allCases.enumerated() {
                let id = Self.role(owner, role)
                result.append(
                    Mailbox(
                        id: id, name: role.rawValue.capitalized, parentId: owner, role: role, sortOrder: index + 1,
                        totalEmails: count(id, unread: false), unreadEmails: count(id, unread: true), myRights: rights))
            }
        }
        return result
    }

    var identities: [Identity] {
        [
            Identity(
                id: IdentityID(mailboxId: Self.personal, address: "ada@example.com"), name: "Ada Lovelace",
                email: "ada@example.com")
        ] + (longIdentity ? [
            Identity(
                id: IdentityID(mailboxId: Self.personal, address: "customer.support@analytical-engines.example.com"),
                name: "Customer Support of the Analytical Engine Company",
                email: "customer.support@analytical-engines.example.com")
        ] : [])
    }
}

struct FakeMailService: MailService {
    let data: FakeMailData

    init(_ data: FakeMailData) {
        self.data = data
    }

    func snapshot() async throws -> ServerSnapshot {
        try data.checkOnline()
        return ServerSnapshot(
            mailboxes: data.mailboxes(), mailboxState: data.stateToken, identities: data.identities, emailState: data.stateToken,
            threadState: data.stateToken)
    }

    func changes(_ request: ChangesRequest) async throws -> ChangesResponse {
        try data.checkOnline()
        func result(_ since: String?, _ ids: ([String], [String], [String])) -> ChangeResult? {
            since.map {
                .changes(
                    ChangeSet(
                        oldState: $0, newState: data.stateToken, hasMoreChanges: false, created: [], updated: ids.0,
                        destroyed: ids.1))
            }
        }
        let since = request.emailSince ?? request.threadSince ?? request.mailboxSince ?? "s0"
        let changed = data.changes(since: since)
        return ChangesResponse(
            mailbox: result(request.mailboxSince, (data.mailboxes().map(\.id).filter { _ in !changed.updated.isEmpty || !changed.destroyed.isEmpty }, [], [])),
            email: result(request.emailSince, (changed.updated, changed.destroyed, [])),
            thread: result(request.threadSince, (changed.threads, [], [])),
            identities: request.includeIdentities ? data.identities : nil)
    }

    func fetch(_ request: FetchRequest) async throws -> FetchResponse {
        try data.checkOnline()
        let mailboxes = data.mailboxes()
        let all = data.allMessages.map(\.summary)
        var response = FetchResponse()
        for id in request.mailboxIds {
            if let mailbox = mailboxes.first(where: { $0.id == id }) { response.mailboxes.append(mailbox) } else { response.missingMailboxIds.append(id) }
        }
        for id in request.emailIds {
            if let message = data.message(id) { response.emails.append(message.summary) } else { response.missingEmailIds.append(id) }
        }
        for id in request.threadIds {
            let members = all.filter { $0.threadId == id }.sorted { ($0.receivedAt, $0.id) < ($1.receivedAt, $1.id) }
            if members.isEmpty {
                response.missingThreadIds.append(id)
            } else {
                response.threads.append(ServerThread(id: id, emailIds: members.map(\.id)))
            }
        }
        return response
    }

    func queryEmailIds(_ queries: [EmailListQuery]) async throws -> [[String]] {
        try data.checkOnline()
        let all = data.allMessages.map(\.summary)
        return queries.map { query in
            let ids = all.filter { $0.mailboxIds.contains(query.mailboxId) }
                .sorted { ($0.receivedAt, $0.id) > ($1.receivedAt, $1.id) }.map(\.id)
            let start = query.anchor.flatMap { ids.firstIndex(of: $0) }.map { $0 + query.anchorOffset } ?? query.position
            guard start < ids.count else { return [] }
            return Array(ids[start...].prefix(query.limit))
        }
    }

    func update(emailId: String, _ change: EmailChange) async throws -> SetOutcome {
        try data.checkOnline()
        let found = data.mutate(emailId) { summary in
            switch change {
            case .keywords(let add, let remove): summary.keywords = summary.keywords.union(add).subtracting(remove)
            case .move(let mailboxId): summary.mailboxIds = [mailboxId]
            }
        }
        return found ? .done : .rejected(SetRejection(type: "notFound"))
    }

    func destroy(emailId: String) async throws -> SetOutcome {
        try data.checkOnline()
        return data.destroy(emailId) ? .done : .rejected(SetRejection(type: "notFound"))
    }

    func createDraft(_ draft: EmailDraft, messageId: String, destroying: [String]) async throws -> CreateOutcome {
        try data.checkOnline()
        return .created(id: data.createDraft(draft, messageId: messageId, destroying: destroying))
    }

    func submit(identityId: IdentityID, emailId: String) async throws -> CreateOutcome {
        try data.checkOnline()
        return data.submit(emailId) ? .created(id: "sub-\(emailId)") : .rejected(SetRejection(type: "tooManyRecipients", description: "The fake server refused this message."))
    }

    func lookupSend(messageId: String, draftEmailId: String?) async throws -> SendLookup {
        try data.checkOnline()
        return SendLookup(
            draftExists: draftEmailId.map { data.message($0) != nil }, messages: data.messages(withMessageID: messageId),
            submittedEmailIds: [])
    }

    func stateChanges(onFatalError: @escaping @Sendable (JMAPError) -> Void) -> AsyncStream<Void> {
        data.connectionOpened()
        let data = data
        return AsyncStream { continuation in
            continuation.onTermination = { _ in data.connectionClosed() }
        }
    }
}

struct FakeMailBackend: MailBackend {
    let data: FakeMailData

    init(_ data: FakeMailData) {
        self.data = data
    }

    func detail(emailId: String) async throws -> EmailDetail {
        try data.checkOnline()
        guard let message = data.message(emailId) else { throw LoadFailure.notFound }
        return EmailDetail(summary: message.summary, textBody: message.text, htmlBody: message.html, attachments: message.attachments)
    }

    func search(filter: EmailFilter, limit: Int) async throws -> [EmailSummary] {
        try data.checkOnline()
        return []
    }

    /// The raw source of a message (`msg~<id>`), or a file of the size the attachment claims.
    func downloadAttachment(blobId: BlobRef, name: String, type: String, to destination: URL) async throws {
        try data.checkOnline()
        if blobId.kind == .message {
            guard let message = data.message(blobId.id) else { throw LoadFailure.notFound }
            let from = message.summary.from.first.map { "\($0.name ?? "") <\($0.email)>" } ?? ""
            let source = [
                "From: \(from)", "To: ada@example.com", "Subject: \(message.summary.subject ?? "")",
                "Message-ID: <\(message.summary.id)@example.com>", "Content-Type: text/plain; charset=utf-8", "",
                message.text ?? "",
            ].joined(separator: "\r\n")
            try Data(source.utf8).write(to: destination)
            return
        }
        let size = data.allMessages.flatMap(\.attachments).first { $0.blobId == blobId }?.size ?? 0
        try Data(repeating: 0x41, count: size).write(to: destination)
    }

    func upload(_ data: Data, type: String, name: String) async throws -> BlobRef {
        try self.data.checkOnline()
        return BlobRef(kind: .upload, id: UUID().uuidString)
    }
}
#endif
