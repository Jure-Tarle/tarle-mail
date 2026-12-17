import Foundation
import Observation
import TMModel
import TMServerAPI
import TMStore
import TMSync

/// What a message list shows: one mailbox or one of the unified views of the sidebar.
public enum MailSelection: Hashable, Sendable {
    /// The inbox of every mailbox of the account.
    case allInboxes
    /// Mail with the `$flagged` keyword, in every mailbox.
    case flagged
    /// Snoozed and scheduled mail come from the Tarle extras (`mail:extras`), not from the cache.
    case snoozed
    case scheduled
    case drafts
    case sent
    /// A JMAP mailbox id: a system folder or a user folder.
    case mailbox(String)
}

public enum SidebarCount: Hashable, Sendable {
    case unread(Int)
    /// For Drafts: the number of messages, which is what a user wants to know there.
    case total(Int)

    public var value: Int {
        switch self {
        case .unread(let value), .total(let value): value
        }
    }
}

public struct SidebarEntry: Identifiable, Hashable, Sendable {
    public var id: String
    /// What the row shows: for a user folder named `Projects/2024`, `2024` at depth 1.
    public var title: String
    public var selection: MailSelection
    public var role: SystemRole?
    public var depth: Int
    public var count: SidebarCount?
}

/// One Tarle Mail mailbox with its folders: the user's own or a shared one (``permission`` is its badge).
public struct MailboxGroup: Identifiable, Hashable, Sendable {
    public var id: String
    /// The full address of the mailbox where it is known: several mailboxes often share the part before the `@`.
    public var name: String
    /// The display name the mailbox has besides its address, if any.
    public var displayName: String?
    public var isShared: Bool
    /// The user's level of access; nil until `GET /api/v1/me` has been fetched.
    public var permission: MailboxPermission?
    public var unreadCount: Int
    /// Inbox, Drafts, Sent, Archive, Spam and Trash, in this order, as far as the mailbox has them.
    public var roleFolders: [SidebarEntry]
    /// User folders in tree order: a name with `/` nests (`Projects/2024` below `Projects`).
    public var customFolders: [SidebarEntry]

    public init(
        id: String, name: String, displayName: String? = nil, isShared: Bool, permission: MailboxPermission? = nil,
        unreadCount: Int, roleFolders: [SidebarEntry], customFolders: [SidebarEntry]
    ) {
        self.id = id
        self.name = name
        self.displayName = displayName
        self.isShared = isShared
        self.permission = permission
        self.unreadCount = unreadCount
        self.roleFolders = roleFolders
        self.customFolders = customFolders
    }
}

/// The sidebar: favorites, one group per mailbox, unread counts and the sync status.
@MainActor
@Observable
public final class MailboxListModel {
    public enum State: Equatable {
        case loading
        case loaded
        /// Synced, and the account has no mailbox at all.
        case empty
        case failed(LoadFailure)
    }

    public let session: AccountSession
    public private(set) var state: State = .loading
    public private(set) var favorites: [SidebarEntry] = []
    public private(set) var groups: [MailboxGroup] = []
    public private(set) var snoozedCount = 0
    public private(set) var scheduledCount = 0
    /// Why the last folder action (create, rename, delete, mark all read) failed; each new action clears it.
    public private(set) var folderFailure: LoadFailure?

    private var task: Task<Void, Never>?
    private var extrasTask: Task<Void, Never>?
    private var cachedMailboxes: [Mailbox] = []

    public init(session: AccountSession) {
        self.session = session
    }

    public var syncStatus: SyncStatus { session.syncStatus }

    /// One line for the sidebar footer.
    public var statusText: String {
        switch session.syncStatus {
        case .idle: String(localized: "Waiting to sync")
        case .syncing: String(localized: "Syncing…")
        case .upToDate(let date): String(localized: "Updated \(date.formatted(date: .omitted, time: .shortened))")
        case .offline: String(localized: "Offline")
        case .authFailed: String(localized: "Sign in again")
        case .error: String(localized: "Sync failed")
        }
    }

    /// Loads the sidebar and keeps it current until ``stop()``.
    /// Called again while running (the view appeared again), it only reads the sidebar again. The read runs in a task
    /// of its own: SwiftUI cancels a view's task when the view goes away for a moment, and a cancelled read left the
    /// sidebar empty until a change came.
    public func start() async {
        guard task == nil else { return await Task { await self.reload() }.value }
        let changes = session.changes(of: [.mailboxes, .emails()])
        task = Task { [weak self] in
            for await _ in changes {
                await self?.reload()
            }
        }
        await Task { await self.reload() }.value
    }

    public func stop() {
        task?.cancel()
        task = nil
        extrasTask?.cancel()
        extrasTask = nil
    }

    /// Pull to refresh: a sync pass, then the sidebar is read again.
    public func refresh() async {
        await session.refresh()
        await reload()
    }

    public func reload() async {
        let mailboxes: [Mailbox]
        do {
            mailboxes = try await session.services.store.mailboxes()
        } catch is CancellationError {
            return
        } catch {
            state = .failed(LoadFailure(error))
            return
        }
        build(from: mailboxes)
        state = Self.state(mailboxes: mailboxes, status: session.syncStatus)
        if session.features.extras, extrasTask == nil {
            extrasTask = Task { [weak self] in
                await self?.loadExtrasCounts()
                self?.extrasTask = nil
            }
        }
    }

    /// Snoozed and scheduled counts come from the server; a failure keeps the last numbers.
    func loadExtrasCounts() async {
        guard session.features.extras, let counts = try? await session.services.api.mailExtras.counts() else { return }
        snoozedCount = counts.folders.snoozed.total
        scheduledCount = counts.folders.scheduled.total
        build(from: cachedMailboxes)
    }

    private static func state(mailboxes: [Mailbox], status: SyncStatus) -> State {
        if !mailboxes.isEmpty { return .loaded }
        switch status {
        case .idle, .syncing: return .loading
        case .upToDate: return .empty
        case .offline: return .failed(.offline)
        case .authFailed: return .failed(.unauthorized)
        case .error(let failure): return .failed(LoadFailure(failure))
        }
    }

    // MARK: Folders

    /// Whether the user may create, rename and delete folders in the Tarle Mail mailbox `mailboxId` (or in one of its
    /// folders): the `full_access` permission from `GET /api/v1/me`. Unknown until the profile is fetched.
    public func canManageFolders(in mailboxId: String) -> Bool {
        session.services.permissions.permission(for: mailboxId)?.canManage == true
    }

    /// Creates the folder `name` in the Tarle Mail mailbox `mailboxId`, below the user folder `parent` when given (the
    /// server nests by name: `Projects/2024`). Syncs afterwards, so the sidebar shows it. False with ``folderFailure``
    /// set when the user may not, the name is unusable or the server refuses.
    @discardableResult
    public func createFolder(name: String, parent: String? = nil, in mailboxId: String) async -> Bool {
        await manageFolder(in: mailboxId) { backend in
            let owner = MailboxRef.owner(of: mailboxId)
            let leaf = try Self.folderLeaf(name)
            var path = leaf
            if let parent {
                guard let record = self.userFolder(parent), MailboxRef.owner(of: record.id) == owner else {
                    throw LoadFailure.failed(String(localized: "The folder cannot be used as a parent."))
                }
                path = record.name + "/" + leaf
            }
            try self.requireFreeName(path, owner: owner, excluding: [])
            _ = try await backend.createFolder(name: path, in: owner)
        }
    }

    /// Gives the user folder `id` a new name (the last path component), and the folders nested below it the matching
    /// path, in one server call.
    @discardableResult
    public func renameFolder(_ id: String, to name: String) async -> Bool {
        await manageFolder(in: id) { backend in
            guard let record = self.userFolder(id) else { throw LoadFailure.failed(String(localized: "Only your own folders can be renamed.")) }
            let leaf = try Self.folderLeaf(name)
            var components = record.name.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            if components.isEmpty { components = [record.name] }
            components[components.count - 1] = leaf
            let path = components.joined(separator: "/")
            guard path != record.name else { return }
            let owner = MailboxRef.owner(of: id)
            let nested = self.cachedMailboxes.filter {
                $0.role == nil && MailboxRef.owner(of: $0.id) == owner && $0.name.hasPrefix(record.name + "/")
            }
            try self.requireFreeName(path, owner: owner, excluding: Set([id] + nested.map(\.id)))
            var renames = [id: path]
            for child in nested { renames[child.id] = path + child.name.dropFirst(record.name.count) }
            try await backend.renameFolders(renames)
        }
    }

    /// Deletes the user folder `id`; its mail moves to Trash. Folders nested below it stay.
    @discardableResult
    public func deleteFolder(_ id: String) async -> Bool {
        await manageFolder(in: id) { backend in
            guard self.userFolder(id) != nil else { throw LoadFailure.failed(String(localized: "Only your own folders can be deleted.")) }
            try await backend.deleteFolder(id: id)
        }
    }

    /// Marks every unread message of `mailboxId` in the cache as read, through the outbox: the cache changes at once
    /// and the server follows. Mail the cache has not loaded yet is not touched.
    @discardableResult
    public func markAllRead(in mailboxId: String) async -> Bool {
        folderFailure = nil
        guard await session.services.capabilities(ofMailbox: mailboxId).canMarkRead else {
            folderFailure = .forbidden
            return false
        }
        do {
            var cursor: EmailCursor?
            while true {
                let page = try await session.services.store.emails(
                    withoutKeyword: .seen, inMailbox: mailboxId, limit: 200, before: cursor)
                guard let last = page.last else { break }
                for email in page { try await session.services.outbox.setKeywords(emailId: email.id, add: [.seen]) }
                cursor = EmailCursor(last)
            }
        } catch {
            folderFailure = LoadFailure(error)
        }
        session.notifyChanged()
        await reload()
        return folderFailure == nil
    }

    /// Checks the permission, runs `work` against the backend, then syncs and reloads the sidebar.
    private func manageFolder(in mailboxId: String, _ work: (any MailBackend) async throws -> Void) async -> Bool {
        folderFailure = nil
        guard canManageFolders(in: mailboxId) else {
            folderFailure = .forbidden
            return false
        }
        do {
            try await work(session.services.backend)
        } catch {
            folderFailure = LoadFailure(error)
            return false
        }
        await refresh()
        return true
    }

    private func userFolder(_ id: String) -> Mailbox? {
        guard let record = cachedMailboxes.first(where: { $0.id == id }), record.role == nil,
            case .folder? = MailboxRef(encoded: id)
        else { return nil }
        return record
    }

    private func requireFreeName(_ path: String, owner: String, excluding: Set<String>) throws {
        let taken = cachedMailboxes.contains {
            $0.role == nil && !excluding.contains($0.id) && MailboxRef.owner(of: $0.id) == owner
                && $0.name.caseInsensitiveCompare(path) == .orderedSame
        }
        if taken { throw LoadFailure.failed(String(localized: "A folder with this name already exists.")) }
    }

    /// One path component: trimmed, not empty, without `/` (which would nest it).
    private static func folderLeaf(_ name: String) throws -> String {
        let leaf = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if leaf.isEmpty || leaf.contains("/") {
            throw LoadFailure.failed(String(localized: "A folder name cannot be empty or contain “/”."))
        }
        return leaf
    }

    // MARK: Building

    private func build(from mailboxes: [Mailbox]) {
        cachedMailboxes = mailboxes
        let profileMailboxes = Dictionary(
            (session.profile?.mailboxes ?? []).map { ($0.id, $0) }) { first, _ in first }
        var byOwner: [String: [Mailbox]] = [:]
        for mailbox in mailboxes {
            byOwner[MailboxRef.owner(of: mailbox.id), default: []].append(mailbox)
        }
        let byId = Dictionary(mailboxes.map { ($0.id, $0) }) { first, _ in first }

        var built: [MailboxGroup] = []
        for (owner, members) in byOwner {
            let profile = profileMailboxes[owner]
            let root = members.first { MailboxRef(encoded: $0.id) == .account(mailboxId: owner) }
            let name = profile?.address ?? profile?.displayName ?? root?.name ?? owner
            let displayName = profile?.displayName.flatMap { $0.isEmpty || $0 == name ? nil : $0 }
            let permission = profile?.permission
            let roles = members.compactMap { mailbox -> SidebarEntry? in
                guard let role = mailbox.role else { return nil }
                return SidebarEntry(
                    id: mailbox.id, title: Self.title(of: role), selection: .mailbox(mailbox.id), role: role, depth: 0,
                    count: role == .drafts ? .total(mailbox.totalEmails) : .unread(mailbox.unreadEmails))
            }.sorted { Self.order(of: $0.role) < Self.order(of: $1.role) }
            let custom = members.filter { $0.role == nil && MailboxRef(encoded: $0.id) != .account(mailboxId: owner) }
                .map { Self.folderEntry($0, owner: owner, byId: byId) }
                .sorted { $0.path.lowercased() < $1.path.lowercased() }
            built.append(
                MailboxGroup(
                    id: owner, name: name, displayName: displayName, isShared: profile?.type == .shared, permission: permission,
                    unreadCount: roles.filter { $0.role == .inbox }.map { $0.count?.value ?? 0 }.reduce(0, +),
                    roleFolders: roles, customFolders: custom.map(\.entry)))
        }
        groups = built.sorted { lhs, rhs in
            let lhsPrimary = profileMailboxes[lhs.id]?.isPrimary ?? false
            let rhsPrimary = profileMailboxes[rhs.id]?.isPrimary ?? false
            if lhsPrimary != rhsPrimary { return lhsPrimary }
            return (lhs.isShared ? 1 : 0, lhs.name.lowercased(), lhs.id) < (rhs.isShared ? 1 : 0, rhs.name.lowercased(), rhs.id)
        }
        favorites = favorites(for: mailboxes)
    }

    private func favorites(for mailboxes: [Mailbox]) -> [SidebarEntry] {
        func sum(_ role: SystemRole, _ value: (Mailbox) -> Int) -> Int {
            mailboxes.filter { $0.role == role }.map(value).reduce(0, +)
        }
        func entry(_ id: String, _ title: String, _ selection: MailSelection, role: SystemRole? = nil, count: SidebarCount? = nil) -> SidebarEntry {
            SidebarEntry(id: "favorite:\(id)", title: title, selection: selection, role: role, depth: 0, count: count)
        }
        var result = [
            entry("inboxes", String(localized: "All Inboxes"), .allInboxes, role: .inbox, count: .unread(sum(.inbox, \.unreadEmails))),
            entry("flagged", String(localized: "Flagged"), .flagged),
        ]
        if session.features.extras {
            result.append(entry("snoozed", String(localized: "Snoozed"), .snoozed, count: snoozedCount > 0 ? .total(snoozedCount) : nil))
            result.append(entry("scheduled", String(localized: "Scheduled"), .scheduled, count: scheduledCount > 0 ? .total(scheduledCount) : nil))
        }
        result.append(entry("drafts", Self.title(of: .drafts), .drafts, role: .drafts, count: .total(sum(.drafts, \.totalEmails))))
        result.append(entry("sent", Self.title(of: .sent), .sent, role: .sent))
        return result
    }

    private struct FolderRow {
        var entry: SidebarEntry
        var path: String
    }

    /// Nesting from the folder name (`Projects/2024/Alpha`) plus real parents, if the server ever reports them.
    private static func folderEntry(_ mailbox: Mailbox, owner: String, byId: [String: Mailbox]) -> FolderRow {
        var names = mailbox.name.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if names.isEmpty { names = [mailbox.name] }
        var parent = mailbox.parentId
        var hops = 0
        while let current = parent, hops < 8, let record = byId[current], MailboxRef(encoded: record.id) != .account(mailboxId: owner) {
            names.insert(record.name, at: 0)
            parent = record.parentId
            hops += 1
        }
        let entry = SidebarEntry(
            id: mailbox.id, title: names.last ?? mailbox.name, selection: .mailbox(mailbox.id), role: nil,
            depth: names.count - 1, count: .unread(mailbox.unreadEmails))
        return FolderRow(entry: entry, path: names.joined(separator: "/"))
    }

    private static func order(of role: SystemRole?) -> Int {
        [SystemRole.inbox, .drafts, .sent, .archive, .junk, .trash].firstIndex(of: role ?? .inbox) ?? 0
    }

    static func title(of role: SystemRole) -> String {
        switch role {
        case .inbox: String(localized: "Inbox")
        case .drafts: String(localized: "Drafts")
        case .sent: String(localized: "Sent")
        case .archive: String(localized: "Archive")
        case .junk: String(localized: "Spam")
        case .trash: String(localized: "Trash")
        }
    }
}

/// How the mailboxes of the sidebar are ordered: as the model lists them (the primary mailbox, then personal, then
/// shared), by address, or in an order the user arranged.
public enum MailboxGroupSort: String, CaseIterable, Hashable, Sendable {
    case automatic
    case alphabetical
    case custom
}

extension [MailboxGroup] {
    /// The groups in `sort` order. `custom` lists the arranged ids first; a mailbox the user has not placed yet
    /// (a new one) follows in the automatic order.
    public func ordered(by sort: MailboxGroupSort, custom: [String] = []) -> [MailboxGroup] {
        switch sort {
        case .automatic:
            return self
        case .alphabetical:
            return sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
        case .custom:
            let position = Dictionary(custom.enumerated().map { ($1, $0) }) { first, _ in first }
            return enumerated().sorted { lhs, rhs in
                (position[lhs.element.id] ?? Int.max, lhs.offset) < (position[rhs.element.id] ?? Int.max, rhs.offset)
            }.map(\.element)
        }
    }
}
