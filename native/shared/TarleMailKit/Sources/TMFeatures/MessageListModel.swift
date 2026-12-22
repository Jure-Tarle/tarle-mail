import Foundation
import Observation
import TMModel
import TMServerAPI
import TMStore
import TMSync

/// An action on messages of the list (plans/01 M4.1).
public enum MailAction: Hashable, Sendable {
    case archive
    /// From Trash and Drafts the message is destroyed; ``MessageListModel/deleteIsPermanent(ids:)`` tells.
    case delete
    case markSpam
    case notSpam
    /// A JMAP mailbox id of the same Tarle Mail mailbox.
    case move(to: String)
    case setFlagged(Bool)
    case setRead(Bool)
}

public enum DisabledReason: Equatable, Sendable {
    case nothingSelected
    /// The user's permission on the mailbox does not allow it (for example `read_only`).
    case noPermission(MailboxPermission?)
    /// Rows of the server-side lists (snoozed, scheduled) take no cache actions.
    case notAvailableHere
    /// Nothing to do: already archived, already in Spam, already in that mailbox.
    case alreadyDone
    /// Messages cannot move to another Tarle Mail mailbox.
    case otherMailbox
}

public enum ActionAvailability: Equatable, Sendable {
    case enabled
    case disabled(DisabledReason)

    public var isEnabled: Bool { self == .enabled }
}

/// A queued action the server refused (its change was rolled back) or that could not be queued.
public struct ActionError: Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var kind: OutboxKind?
    public var emailIds: [String]
    public var message: String
    /// 403: the account may not do this.
    public var isForbidden: Bool
}

/// One row of a message list with what the user may do to it.
public struct MessageRow: Identifiable, Equatable, Sendable {
    public var email: EmailSummary
    /// JMAP mailbox the message is in, nil for rows from the server-side lists.
    public var mailboxId: String?
    public var capabilities: MailboxCapabilities
    public var isServerBacked: Bool
    /// The messages of the conversation this row stands for; 1 unless the list groups conversations.
    public var threadCount: Int

    public var id: String { email.id }

    public init(
        email: EmailSummary, mailboxId: String? = nil, capabilities: MailboxCapabilities, isServerBacked: Bool = false,
        threadCount: Int = 1
    ) {
        self.email = email
        self.mailboxId = mailboxId
        self.capabilities = capabilities
        self.isServerBacked = isServerBacked
        self.threadCount = threadCount
    }

    public var isUnread: Bool { email.isUnread }
    public var isFlagged: Bool { email.isFlagged }
}

/// The messages of one mailbox or unified view, newest first, with selection, paging and actions.
/// What a mailbox list can be narrowed to (the filter button of the list).
public enum MessageListFilter: String, CaseIterable, Hashable, Sendable {
    case unread
    case flagged
}

@MainActor
@Observable
public final class MessageListModel {
    public enum State: Equatable {
        case loading
        case loaded
        case empty
        /// Offline with nothing cached, 401, 403 (for example a key without `mail:extras`) or another failure.
        case failed(LoadFailure)
    }

    public let session: AccountSession
    public let selection: MailSelection
    public let pageSize: Int
    public private(set) var state: State = .loading
    public private(set) var rows: [MessageRow] = []
    /// Ids of the selected rows; survives reloads for rows that are still listed.
    public var selectedIDs: Set<String> = []
    public private(set) var hasMore = true
    public private(set) var isLoadingOlder = false
    public private(set) var olderFailure: LoadFailure?
    /// Messages that arrived while the list is held (see ``holdsNewMail``); ``showNewMail()`` lists them.
    public private(set) var newMailCount = 0
    /// The view sets this while the user is away from the top. Arrivals are also held while rows are selected, so the
    /// list never moves under the selection.
    public var holdsNewMail = false
    public private(set) var lastError: ActionError?
    /// The list shows one row per conversation (its newest message in this list) with the size of the conversation,
    /// instead of one row per message. Change it with ``setGroupsConversations(_:)``.
    public private(set) var groupsConversations = false
    /// Only unread or only flagged messages; nil lists all. Change it with ``setFilter(_:)``.
    public private(set) var filter: MessageListFilter?
    /// While a search shows its matches in this list (see ``showSearchResults(_:)``).
    public var isShowingSearchResults: Bool { searchResults != nil }

    public var isOffline: Bool { session.syncStatus == .offline }

    private var sources: [String]?
    /// The matches of the running search, in its order; nil lists the selection.
    private var searchResults: [EmailSummary]?
    private var mailboxes: [Mailbox] = []
    private var limit: Int
    private var heldIDs: Set<String> = []
    private var revealHeld = false
    private var serverExhausted = false
    private var hasMoreLocal = false
    private var changesTask: Task<Void, Never>?
    private var eventsTask: Task<Void, Never>?
    /// Reloads overlap when a store change lands while another reload is reading; only the newest read may win.
    private var reloadsStarted = 0
    private var lastAppliedReload = 0
    /// Messages per thread of the last read, for the rows of a grouped list.
    private var threadSizes: [String: Int] = [:]
    /// The last cached message the list has read, where the next cache page starts.
    private var readTail: EmailCursor?
    /// Threads that have a row, while the list is grouped.
    private var listedThreads: Set<String> = []

    public init(session: AccountSession, selection: MailSelection, pageSize: Int = 100, groupsConversations: Bool = false) {
        self.session = session
        self.selection = selection
        self.pageSize = pageSize
        self.groupsConversations = groupsConversations
        limit = pageSize
    }

    // MARK: Lifecycle

    /// Loads the first page and follows sync results and outbox failures until ``stop()``.
    /// Called again while running (the view appeared again), it only reads the list again.
    public func start() async {
        guard changesTask == nil else { return await readUncancelled() }
        let changes = session.changes(of: [.mailboxes, .emails()])
        let events = await session.services.outbox.events()
        changesTask = Task { [weak self] in
            for await _ in changes {
                await self?.reload()
            }
        }
        eventsTask = Task { [weak self] in
            for await event in events {
                if case .failed(let failure) = event {
                    await self?.handle(failure)
                }
            }
        }
        if case .mailbox(let id) = selection {
            await session.services.engine.setVisibleMailbox(id)
        }
        await readUncancelled()
    }

    /// Reads the list in a task of its own. SwiftUI cancels a view's task when the view goes away for a moment (as it
    /// can while the app opens); a cancelled read failed, the list stayed without mail, and no change came to read it
    /// again until the user opened the mailbox anew.
    private func readUncancelled() async {
        await Task { await self.reload() }.value
    }

    public func stop() {
        changesTask?.cancel()
        eventsTask?.cancel()
        changesTask = nil
        eventsTask = nil
    }

    public func dismissError() {
        lastError = nil
    }

    /// Switches between one row per message and one row per conversation, and reads the list again. Server-side lists
    /// (snoozed, scheduled) are never grouped.
    public func setGroupsConversations(_ groups: Bool) async {
        guard groups != groupsConversations else { return }
        groupsConversations = groups
        await reload()
    }

    /// Whether the list can be filtered: the server-side lists (snoozed, scheduled) and search results cannot.
    public var canFilter: Bool { serverView == nil && searchResults == nil }

    /// Lists the matches of a search instead of the selection, so swipes, selection and the edit bar work on them as
    /// on any list; nil ends the search and lists the selection again. Each match is shown as the cache has it now,
    /// so a change made here shows at once.
    public func showSearchResults(_ results: [EmailSummary]?) async {
        let entering = (results == nil) != (searchResults == nil)
        searchResults = results
        if entering { selectedIDs = [] }
        // Back from a search the list is read afresh; nothing is held back against the rows of the search.
        if results == nil { revealHeld = true }
        await reload()
    }

    /// Narrows the list to unread or flagged messages (nil for all) and reads it again from the top.
    public func setFilter(_ filter: MessageListFilter?) async {
        guard canFilter, filter != self.filter else { return }
        self.filter = filter
        limit = pageSize
        serverExhausted = false
        selectedIDs = []
        await reload()
    }

    /// The outbox has rolled the change back by now; the list shows the server's version again.
    private func handle(_ failure: OutboxFailure) async {
        guard !failure.emailIds.isEmpty else { return }
        lastError = ActionError(
            kind: failure.kind, emailIds: failure.emailIds, message: failure.reason, isForbidden: failure.isForbidden)
        await reload()
    }

    // MARK: Loading

    /// Reads the cache again, keeping as many rows as are listed now. Selection and position stay: newer arrivals are
    /// held back while rows are selected or ``holdsNewMail`` is set.
    public func reload() async {
        reloadsStarted += 1
        let ticket = reloadsStarted
        do {
            if let results = searchResults { return try await applySearchResults(results, ticket: ticket) }
            if let failure = unavailable { return fail(failure) }
            let groups = groupsConversations && serverView == nil
            mailboxes = try await session.services.store.mailboxes()
            let fetched: [EmailSummary]
            var cacheShrank = false
            if let server = serverView {
                fetched = try await loadServerPage(server, offset: 0, count: max(limit, rows.count))
            } else {
                sources = MessageFeed.sources(for: selection, mailboxes: mailboxes)
                let feed = MessageFeed(store: session.services.store)
                let page = try await feed.page(
                    sources: sources ?? [], keyword: selection == .flagged ? .flagged : nil, filter: filter, after: nil, limit: limit + 1)
                hasMoreLocal = page.count > limit
                fetched = Array(page.prefix(limit))
                let tail = fetched.last.map { EmailCursor(receivedAt: $0.receivedAt, id: $0.id) }
                // The list ends at newer mail than before: older mail left the cache, and the server may still have it.
                if let previous = readTail { cacheShrank = tail.map { $0.receivedAt > previous.receivedAt } ?? true }
                readTail = tail
            }
            let sizes = groups ? await loadThreadSizes(of: fetched) : [:]
            guard ticket > lastAppliedReload else { return }
            lastAppliedReload = ticket
            threadSizes = sizes
            if cacheShrank { serverExhausted = false }
            apply(fetched)
        } catch is CancellationError {
            // A cancelled read is no failure: the list keeps what it shows, and the next read fills it.
        } catch {
            fail(LoadFailure(error))
        }
    }

    /// The matches as the cache has them now (a change made here shows at once); a match only the server found stays
    /// as the search returned it.
    private func applySearchResults(_ results: [EmailSummary], ticket: Int) async throws {
        let store = session.services.store
        mailboxes = try await store.mailboxes()
        var current: [EmailSummary] = []
        for result in results {
            current.append((try? await store.email(id: result.id)) ?? result)
        }
        guard ticket > lastAppliedReload, searchResults != nil else { return }
        lastAppliedReload = ticket
        heldIDs = []
        newMailCount = 0
        rows = current.map(row(for:))
        listedThreads = []
        selectedIDs.formIntersection(current.map(\.id))
        hasMore = false
        olderFailure = nil
        state = .loaded
    }

    private func apply(_ fetched: [EmailSummary]) {
        let shown = Set(rows.map(\.id))
        let top = rows.first?.email.receivedAt
        let holding = !rows.isEmpty && !revealHeld && (holdsNewMail || !selectedIDs.isEmpty)
        revealHeld = false
        if holding, let top {
            let arrived = fetched.filter { !shown.contains($0.id) && $0.receivedAt >= top }.map(\.id)
            heldIDs.formUnion(arrived)
            heldIDs.formIntersection(fetched.map(\.id))
        } else {
            heldIDs = []
        }
        let visible = fetched.filter { !heldIDs.contains($0.id) }
        let listed = groupsConversations && serverView == nil ? Self.newestPerThread(visible) : visible
        rows = listed.map(row(for:))
        listedThreads = groupsConversations ? Set(listed.map(\.threadId)) : []
        selectedIDs = keepSelection(of: selectedIDs, visible: visible, listed: listed)
        newMailCount = heldIDs.count
        hasMore = serverView != nil ? serverHasMore : (hasMoreLocal || !serverExhausted)
        olderFailure = nil
        state = listed.isEmpty ? emptyState : .loaded
    }

    /// The first message of each thread in a newest-first list, in list order.
    static func newestPerThread(_ emails: [EmailSummary]) -> [EmailSummary] {
        var seen: Set<String> = []
        return emails.filter { seen.insert($0.threadId).inserted }
    }

    /// The selected rows that are still listed; the selected message of a thread that now shows as one row is
    /// replaced by that row, so grouping the list does not drop the open message.
    private func keepSelection(of selected: Set<String>, visible: [EmailSummary], listed: [EmailSummary]) -> Set<String> {
        let listedIDs = Set(listed.map(\.id))
        let rowOfThread = Dictionary(listed.map { ($0.threadId, $0.id) }) { first, _ in first }
        let threadOfEmail = Dictionary(visible.map { ($0.id, $0.threadId) }) { first, _ in first }
        return Set(selected.compactMap { id in
            listedIDs.contains(id) ? id : threadOfEmail[id].flatMap { rowOfThread[$0] }
        })
    }

    /// The messages of each thread among `emails`, from the cached thread; at least the ones listed.
    private func loadThreadSizes(of emails: [EmailSummary]) async -> [String: Int] {
        var sizes = Dictionary(grouping: emails, by: \.threadId).mapValues(\.count)
        for id in sizes.keys {
            if let thread = try? await session.services.store.thread(id: id) {
                sizes[id] = max(sizes[id] ?? 1, thread.emailIds.count)
            }
        }
        return sizes
    }

    /// With nothing to show, what the sync status says decides between loading, empty and a failure.
    private var emptyState: State {
        switch session.syncStatus {
        case .idle, .syncing: .loading
        case .upToDate: .empty
        case .offline: .failed(.offline)
        case .authFailed: .failed(.unauthorized)
        case .error(let failure): .failed(LoadFailure(failure))
        }
    }

    private func fail(_ failure: LoadFailure) {
        // A failure with rows on screen keeps them; the caller sees it through ``olderFailure`` or the sync status.
        if rows.isEmpty { state = .failed(failure) }
    }

    /// Lists the messages held back by ``holdsNewMail``.
    public func showNewMail() async {
        revealHeld = true
        await reload()
    }

    /// The next page: from the cache if it has more, else from the server.
    public func loadOlder() async {
        guard hasMore, !isLoadingOlder else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        olderFailure = nil
        if serverView != nil {
            limit += pageSize
            await reload()
            return
        }
        if hasMoreLocal {
            await appendCachedPage()
            return
        }
        do {
            var loaded = 0
            for source in sources ?? [] {
                loaded += try await session.services.engine.loadOlder(mailboxId: source)
            }
            if loaded == 0 {
                serverExhausted = true
                hasMore = false
                return
            }
        } catch {
            olderFailure = LoadFailure(error)
            return
        }
        // What the server added can sort between rows already read, so the list is read again from the top.
        limit += pageSize
        await reload()
    }

    /// Adds the next page of the cache below the rows shown and keeps the rows built so far, so a page costs the same
    /// at any depth. Falls back to a full read when the cache or the list changed while the page was read.
    private func appendCachedPage() async {
        let tail = readTail
        reloadsStarted += 1
        let ticket = reloadsStarted
        do {
            let feed = MessageFeed(store: session.services.store)
            let page = try await feed.page(
                sources: sources ?? [], keyword: selection == .flagged ? .flagged : nil, filter: filter, after: tail, limit: pageSize + 1)
            let fresh = Array(page.prefix(pageSize))
            let groups = groupsConversations
            let sizes = groups ? await loadThreadSizes(of: fresh) : [:]
            limit += pageSize
            guard ticket > lastAppliedReload, readTail == tail else { return await reload() }
            lastAppliedReload = ticket
            hasMoreLocal = page.count > pageSize
            readTail = fresh.last.map { EmailCursor(receivedAt: $0.receivedAt, id: $0.id) } ?? tail
            threadSizes.merge(sizes) { _, new in new }
            let listed = groups ? fresh.filter { listedThreads.insert($0.threadId).inserted } : fresh
            rows += listed.map(row(for:))
            hasMore = hasMoreLocal || !serverExhausted
        } catch {
            olderFailure = LoadFailure(error)
        }
    }

    // MARK: Server-side views

    private var serverView: MessageListView? {
        switch selection {
        case .snoozed: .snoozed
        case .scheduled: .scheduled
        default: nil
        }
    }

    private var serverHasMore = false

    /// Snoozed and scheduled mail need `mail:extras`; without it the view is permission denied.
    private var unavailable: LoadFailure? {
        serverView != nil && !session.features.extras ? .forbidden : nil
    }

    private func loadServerPage(_ view: MessageListView, offset: Int, count: Int) async throws -> [EmailSummary] {
        let query = MessageListQuery(limit: min(count, 100), offset: offset)
        let page = try await session.services.api.mailExtras.list(view: view, query: query)
        serverHasMore = page.offset + page.messages.count < page.total
        return page.messages.map(EmailSummary.init(listed:))
    }

    private func row(for email: EmailSummary) -> MessageRow {
        guard serverView == nil else {
            return MessageRow(email: email, mailboxId: nil, capabilities: .none, isServerBacked: true)
        }
        let mailboxId = email.mailboxIds.sorted().first
        let record = mailboxId.flatMap { id in mailboxes.first { $0.id == id } }
        let capabilities = mailboxId.map { session.services.capabilities(of: record, id: $0) } ?? .none
        return MessageRow(
            email: email, mailboxId: mailboxId, capabilities: capabilities, isServerBacked: false,
            threadCount: groupsConversations && searchResults == nil ? threadSizes[email.threadId] ?? 1 : 1)
    }

    // MARK: Actions

    private func targets(_ ids: Set<String>?) -> [MessageRow] {
        let wanted = ids ?? selectedIDs
        return rows.filter { wanted.contains($0.id) }
    }

    /// Whether `action` can run on `ids` (the selection by default), or why not, for a disabled button with a reason.
    public func availability(of action: MailAction, ids: Set<String>? = nil) -> ActionAvailability {
        let rows = targets(ids)
        guard !rows.isEmpty else { return .disabled(.nothingSelected) }
        guard rows.allSatisfy({ !$0.isServerBacked }) else { return .disabled(.notAvailableHere) }
        var applicable = 0
        for row in rows {
            switch check(action, row) {
            case .enabled: applicable += 1
            case .disabled(.alreadyDone): continue
            case .disabled(let reason): return .disabled(reason)
            }
        }
        return applicable > 0 ? .enabled : .disabled(.alreadyDone)
    }

    private func check(_ action: MailAction, _ row: MessageRow) -> ActionAvailability {
        let capabilities = row.capabilities
        let denied = ActionAvailability.disabled(.noPermission(capabilities.permission))
        guard let mailboxId = row.mailboxId else { return .disabled(.notAvailableHere) }
        let role = (MailboxRef(encoded: mailboxId)).flatMap { ref -> SystemRole? in
            if case .role(_, let role) = ref { return role }
            return nil
        }
        switch action {
        case .archive:
            guard capabilities.canMove else { return denied }
            return role == .archive ? .disabled(.alreadyDone) : .enabled
        case .delete:
            return capabilities.canDelete ? .enabled : denied
        case .markSpam:
            guard capabilities.canMove else { return denied }
            return role == .junk ? .disabled(.alreadyDone) : .enabled
        case .notSpam:
            guard capabilities.canMove else { return denied }
            return role == .junk ? .enabled : .disabled(.alreadyDone)
        case .move(let target):
            guard capabilities.canMove else { return denied }
            guard MailboxRef.owner(of: target) == MailboxRef.owner(of: mailboxId) else { return .disabled(.otherMailbox) }
            return target == mailboxId ? .disabled(.alreadyDone) : .enabled
        case .setFlagged(let flagged):
            guard capabilities.canFlag else { return denied }
            return row.isFlagged == flagged ? .disabled(.alreadyDone) : .enabled
        case .setRead(let read):
            guard capabilities.canMarkRead else { return denied }
            return row.isUnread == read ? .enabled : .disabled(.alreadyDone)
        }
    }

    /// True when deleting would destroy the messages for good (from Trash or Drafts): the UI asks first.
    public func deleteIsPermanent(ids: Set<String>? = nil) -> Bool {
        targets(ids).contains { row in
            guard let mailboxId = row.mailboxId, case .role(_, let role)? = MailboxRef(encoded: mailboxId) else { return false }
            return role == .trash || role == .drafts
        }
    }

    /// Queues `action` for each applicable row: the cache changes at once, the server follows, and a refusal comes
    /// back as ``lastError`` after the change was rolled back. Rows the action does not apply to are skipped.
    public func perform(_ action: MailAction, ids: Set<String>? = nil) async {
        guard availability(of: action, ids: ids).isEnabled else { return }
        let outbox = session.services.outbox
        do {
            for row in targets(ids) where check(action, row) == .enabled {
                guard let mailboxId = row.mailboxId else { continue }
                let owner = MailboxRef.owner(of: mailboxId)
                switch action {
                case .archive:
                    try await outbox.move(emailId: row.id, from: mailboxId, to: MailboxRef.role(mailboxId: owner, role: .archive).encoded)
                case .delete:
                    try await outbox.delete(emailId: row.id)
                case .markSpam:
                    try await outbox.move(emailId: row.id, from: mailboxId, to: MailboxRef.role(mailboxId: owner, role: .junk).encoded)
                case .notSpam:
                    try await outbox.move(emailId: row.id, from: mailboxId, to: MailboxRef.role(mailboxId: owner, role: .inbox).encoded)
                case .move(let target):
                    try await outbox.move(emailId: row.id, from: mailboxId, to: target)
                case .setFlagged(let flagged):
                    try await outbox.setKeywords(
                        emailId: row.id, add: flagged ? [.flagged] : [], remove: flagged ? [] : [.flagged])
                case .setRead(let read):
                    try await outbox.setKeywords(emailId: row.id, add: read ? [.seen] : [], remove: read ? [] : [.seen])
                }
            }
        } catch {
            let failure = LoadFailure(error)
            lastError = ActionError(
                kind: nil, emailIds: Array(ids ?? selectedIDs), message: String(describing: failure),
                isForbidden: failure == .forbidden)
        }
        session.notifyChanged()
        await reload()
    }
}
