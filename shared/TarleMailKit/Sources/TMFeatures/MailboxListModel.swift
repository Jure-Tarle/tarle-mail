import Foundation
import Observation
import TMModel
import TMServerAPI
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
    public var name: String
    public var isShared: Bool
    /// The user's level of access; nil until `GET /api/v1/me` has been fetched.
    public var permission: MailboxPermission?
    public var unreadCount: Int
    /// Inbox, Drafts, Sent, Archive, Spam and Trash, in this order, as far as the mailbox has them.
    public var roleFolders: [SidebarEntry]
    /// User folders in tree order: a name with `/` nests (`Projects/2024` below `Projects`).
    public var customFolders: [SidebarEntry]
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
    public func start() async {
        guard task == nil else { return }
        let changes = session.changes(of: [.mailboxes, .emails()])
        task = Task { [weak self] in
            for await _ in changes {
                await self?.reload()
            }
        }
        await reload()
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
            let name = profile?.displayName ?? profile?.address ?? root?.name ?? owner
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
                    id: owner, name: name, isShared: profile?.type == .shared, permission: permission,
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
