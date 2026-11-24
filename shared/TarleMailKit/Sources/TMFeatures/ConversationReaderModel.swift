import Foundation
import Observation
import TMModel
import TMStore

/// The whole conversation of the open message (plans/01 M3.3): the messages of its thread, oldest first, which of them
/// are expanded, and the message the actions apply to. Every message is rendered by a `ReaderModel` of its own, so each
/// body goes through the same safe renderer, remote-content decision and mark-as-read policy as a single message.
///
/// The opened message is rendered by ``primary``, which the caller opens; the others get a reader when they expand.
@MainActor
@Observable
public final class ConversationReaderModel {
    public let primary: ReaderModel
    /// The cached messages of the thread, oldest first. Empty while the opened message is not in the cache.
    public private(set) var messages: [EmailSummary] = []
    /// The message the user opened; it and the newest one start expanded.
    public private(set) var openedID: String?
    public private(set) var expandedIDs: Set<String> = []
    /// The message the user last touched in the conversation; nil means the opened one.
    public private(set) var activeID: String?
    /// Every message starts expanded (the "open all messages of a conversation" preference).
    public var expandsAll: Bool

    /// Filled by ``reader(for:)`` while a view body runs, so it is not observed.
    @ObservationIgnored private var siblings: [String: ReaderModel] = [:]
    @ObservationIgnored private var changesTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    public init(primary: ReaderModel, expandsAll: Bool = false) {
        self.primary = primary
        self.expandsAll = expandsAll
    }

    /// The message that Reply, View Original, Save Attachments and the like address.
    public var activeMessageID: String? { activeID ?? openedID }

    /// More than one message: the reader shows the conversation, not a single message.
    public var isConversation: Bool { messages.count > 1 }

    /// Every message is expanded, so the next step is "collapse all".
    public var isFullyExpanded: Bool { !messages.isEmpty && messages.allSatisfy { expandedIDs.contains($0.id) } }

    public func isExpanded(_ id: String) -> Bool { expandedIDs.contains(id) }

    /// The reader of one message: ``primary`` for the opened one, else a reader made when it is first needed.
    public func reader(for id: String) -> ReaderModel {
        if id == openedID { return primary }
        if let existing = siblings[id] { return existing }
        let reader = ReaderModel(
            session: primary.session, markReadPolicy: primary.markReadPolicy, linkPolicy: primary.linkPolicy,
            imageScheme: primary.imageScheme)
        siblings[id] = reader
        return reader
    }

    // MARK: Loading

    /// Reads the thread of `emailId` from the cache, expands the opened and the newest message (or all of them), opens
    /// the readers of the expanded others, and follows the cache until ``close()``.
    public func open(emailId: String) async {
        close()
        openedID = emailId
        let current = generation
        await reload()
        guard current == generation else { return }
        expandedIDs = expandsAll ? Set(messages.map(\.id)) : Set([emailId] + [messages.last?.id].compactMap { $0 })
        let changes = primary.session.changes(of: [.emails(), .threads])
        changesTask = Task { [weak self] in
            for await _ in changes {
                await self?.reload()
            }
        }
        await openExpandedSiblings()
    }

    /// Forgets the conversation and cancels the readers of the other messages.
    public func close() {
        generation += 1
        changesTask?.cancel()
        changesTask = nil
        for reader in siblings.values { reader.close() }
        siblings = [:]
        messages = []
        openedID = nil
        activeID = nil
        expandedIDs = []
    }

    /// Reads the thread again; messages that arrived show up collapsed, messages that went away leave.
    private func reload() async {
        guard let openedID else { return }
        let store = primary.session.services.store
        let current = generation
        guard let email = try? await store.email(id: openedID) else { return }
        var found: [EmailSummary] = []
        if let thread = try? await store.thread(id: email.threadId) {
            found = (try? await store.emails(ids: thread.emailIds)) ?? []
        }
        if !found.contains(where: { $0.id == email.id }) { found.append(email) }
        guard current == generation else { return }
        messages = found.sorted { ($0.receivedAt, $0.id) < ($1.receivedAt, $1.id) }
        expandedIDs.formIntersection(messages.map(\.id))
    }

    private func openExpandedSiblings() async {
        let current = generation
        for message in messages where expandedIDs.contains(message.id) && message.id != openedID {
            await openSibling(message.id)
            guard current == generation else { return }
        }
    }

    private func openSibling(_ id: String) async {
        let reader = reader(for: id)
        guard reader.emailId != id else { return }
        await reader.open(emailId: id)
    }

    // MARK: Expanding

    /// Expands or collapses one message; an expanded message becomes the active one.
    public func toggle(_ id: String) async {
        guard messages.contains(where: { $0.id == id }) else { return }
        if expandedIDs.remove(id) != nil { return }
        expandedIDs.insert(id)
        activeID = id
        if id != openedID { await openSibling(id) }
    }

    public func expandAll() async {
        expandedIDs = Set(messages.map(\.id))
        await openExpandedSiblings()
    }

    /// Collapses every message; the opened one stays the active message.
    public func collapseAll() {
        expandedIDs = []
    }

    /// Makes `id` the message the actions apply to.
    public func activate(_ id: String) {
        guard messages.contains(where: { $0.id == id }) else { return }
        activeID = id
    }
}
