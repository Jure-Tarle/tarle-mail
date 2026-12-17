import Foundation
import Observation
import TMModel
import TMServerAPI

/// One Drive place: a view (My Files, Shared with me, Email attachments, Trash) or a folder in it, with sorting,
/// search, type filter, storage, and the actions of plans/01 M8.1-M8.2 and plans/02 I8.1-I8.2.
@MainActor
@Observable
public final class DriveBrowserModel {
    public enum State: Equatable {
        case loading
        case loaded
        /// The place has no items (with a search or filter: no matches; see ``isFiltering``).
        case empty
        /// The account has no Drive: the key lacks the scope, or the administrator switched Drive off.
        case driveDisabled
        /// Offline with nothing loaded; with items loaded they stay and ``State`` still says offline.
        case offline
        /// 403 from the server.
        case forbidden
        case failed(LoadFailure)
    }

    public static let bulkLimit = 200

    public let session: AccountSession
    public let view: DriveView
    public private(set) var folderID: String?
    public private(set) var state: State = .loading
    public private(set) var path: [DriveCrumb] = []
    /// The user's role on the listed place.
    public private(set) var listingRole: DriveRole = .view
    public private(set) var storageUsed: Int64 = 0
    /// Nil without a quota.
    public private(set) var storageLimit: Int64?
    public var sortKey: DriveSortKey = .name
    public var sortAscending = true
    public private(set) var searchText = ""
    public private(set) var typeFilter: DriveTypeFilter = .all
    /// Ids of the selected rows; rows that disappear on reload leave the selection.
    public var selectedIDs: Set<String> = []
    public private(set) var lastError: DriveActionError?

    /// Counts the listings (and failures) applied so far; ``changes()`` yields each time it grows.
    public private(set) var revision = 0

    private var entries: [DriveEntry] = []
    @ObservationIgnored private let changeSignal = ChangeSignal()
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var followTask: Task<Void, Never>?

    public init(
        session: AccountSession, view: DriveView = .my, folderID: String? = nil, debounce: Duration = .milliseconds(300),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.session = session
        self.view = view
        self.folderID = folderID
        self.debounce = debounce
        self.sleep = sleep
    }

    // MARK: Derived state

    /// Folders first, then by ``sortKey``; ties by name.
    public var rows: [DriveRow] {
        let key = sortKey
        let ascending = sortAscending
        func precedes(_ a: DriveEntry, _ b: DriveEntry) -> Bool {
            let order: ComparisonResult
            switch key {
            case .name: order = a.name.localizedStandardCompare(b.name)
            case .date: order = a.updatedAt.compare(b.updatedAt)
            case .size: order = a.size < b.size ? .orderedAscending : (a.size > b.size ? .orderedDescending : .orderedSame)
            case .owner: order = a.ownerName.localizedStandardCompare(b.ownerName)
            }
            if order == .orderedSame { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return (order == .orderedAscending) == ascending
        }
        let folders = entries.filter { $0.kind == .folder }.sorted(by: precedes)
        let files = entries.filter { $0.kind == .file }.sorted(by: precedes)
        return (folders + files).map(DriveRow.init)
    }

    public var isFiltering: Bool { !searchText.isEmpty || typeFilter != .all }

    /// Share of the quota in use, 0 to 1; nil without a quota.
    public var storageFraction: Double? {
        guard let limit = storageLimit, limit > 0 else { return nil }
        return min(1, Double(storageUsed) / Double(limit))
    }

    /// New folders and uploads go into the listed place: My Files, or a shared folder the user may edit.
    public var canAddItems: Bool {
        guard listingRole != .view else { return false }
        return view == .my || (view == .shared && folderID != nil)
    }

    public var selectedRows: [DriveRow] {
        rows.filter { selectedIDs.contains($0.id) }
    }

    /// Whether `action` is open for every row in `ids` (and there is at least one).
    public func canPerform(_ action: DriveAction, on ids: Set<String>) -> Bool {
        let chosen = rows.filter { ids.contains($0.id) }
        return !chosen.isEmpty && chosen.count == ids.count && chosen.allSatisfy { $0.allows(action) }
    }

    // MARK: Loading

    /// Loads the listing for the current place, search and filter.
    public func reload() async {
        generation += 1
        let current = generation
        if state != .loaded && state != .empty { state = .loading }
        guard await driveIsAvailable() else {
            guard current == generation else { return }
            entries = []
            publishChange()
            return
        }
        do {
            let listing = try await session.services.api.drive.list(
                view: view, parent: folderID, query: searchText.isEmpty ? nil : searchText,
                types: typeFilter.category.map { [$0] } ?? [])
            guard current == generation else { return }
            entries = listing.items
            path = listing.path
            listingRole = listing.role
            storageUsed = listing.storageUsed
            storageLimit = listing.storageLimit
            selectedIDs.formIntersection(listing.items.map(\.id))
            state = listing.items.isEmpty ? .empty : .loaded
            publishChange()
        } catch {
            guard current == generation else { return }
            apply(LoadFailure(error))
            publishChange()
        }
    }

    private func publishChange() {
        revision += 1
        changeSignal.send()
    }

    /// Yields after every load that finished, also when it changed only the items (a new folder, a rename), so an app
    /// needs no loop of its own. The ``rows`` themselves are observable too. Ends when the consumer stops iterating.
    public func changes() -> AsyncStream<Void> {
        changeSignal.stream()
    }

    /// False, with the state set, when the account cannot use Drive right now.
    private func driveIsAvailable() async -> Bool {
        if session.features.drive { return true }
        // The profile that says whether Drive is on may not have arrived yet.
        if session.profile == nil, session.account.keyKind == .device {
            await session.refreshProfile()
            if session.features.drive { return true }
        }
        if session.profile == nil, let failure = session.profileFailure {
            apply(failure)
        } else {
            state = .driveDisabled
        }
        return false
    }

    private func apply(_ failure: LoadFailure) {
        switch failure {
        case .offline: state = .offline
        case .forbidden: state = .forbidden
        default: state = .failed(failure)
        }
    }

    /// Typing in the search field: waits for the pause, then reloads. A newer call supersedes an older one.
    public func updateSearch(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != searchText else { return }
        searchText = trimmed
        generation += 1
        let current = generation
        do {
            try await sleep(debounce)
        } catch {
            return
        }
        guard current == generation else { return }
        await reload()
    }

    public func setTypeFilter(_ filter: DriveTypeFilter) async {
        guard filter != typeFilter else { return }
        typeFilter = filter
        await reload()
    }

    /// Reloads whenever an upload of `queue` finishes. Runs until ``stopFollowing()``.
    public func follow(_ queue: UploadQueueModel) {
        followTask?.cancel()
        let completions = queue.completions()
        followTask = Task { [weak self] in
            for await _ in completions {
                await self?.reload()
            }
        }
    }

    public func stopFollowing() {
        followTask?.cancel()
        followTask = nil
    }

    // MARK: Navigation

    /// Opens a folder of the listing (a row's `id`), or the top of the view with nil.
    public func open(folder id: String?) async {
        folderID = id
        searchText = ""
        selectedIDs = []
        path = []
        await reload()
    }

    public func clearError() {
        lastError = nil
    }

    // MARK: Actions

    /// Files and folders the user may move `ids` into: their own folders, minus the items themselves and what is
    /// inside them. Nil when the folder list could not be loaded (see ``lastError``).
    public func moveTargets(for ids: Set<String>) async -> [DriveFolder]? {
        do {
            let all = try await session.services.api.drive.folders()
            var blocked = ids
            var grew = true
            while grew {
                grew = false
                for folder in all where !blocked.contains(folder.id) {
                    if let parent = folder.parentId, blocked.contains(parent) {
                        blocked.insert(folder.id)
                        grew = true
                    }
                }
            }
            return all.filter { !blocked.contains($0.id) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch {
            lastError = DriveActionError(.failed(LoadFailure(error)))
            return nil
        }
    }

    @discardableResult
    public func createFolder(named name: String) async -> Bool {
        guard canAddItems else { return fail(.notAllowed) }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fail(.invalidName) }
        return await run { _ = try await $0.createFolder(name: trimmed, parentID: self.folderID) }
    }

    @discardableResult
    public func rename(id: String, to name: String) async -> Bool {
        guard canPerform(.rename, on: [id]) else { return fail(.notAllowed) }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fail(.invalidName) }
        return await run { _ = try await $0.rename(id: id, to: trimmed) }
    }

    /// `folderID` nil moves to the top level of My Files.
    @discardableResult
    public func move(ids: Set<String>, to folderID: String?) async -> Bool {
        guard canPerform(.move, on: ids) else { return fail(.notAllowed) }
        if let folderID, ids.contains(folderID) { return fail(.cannotMoveIntoItself) }
        return await runBulk(.move, ids: Array(ids), parentID: folderID)
    }

    @discardableResult
    public func trash(ids: Set<String>) async -> Bool {
        guard canPerform(.trash, on: ids) else { return fail(.notAllowed) }
        return await runChange(.trash, ids: ids)
    }

    @discardableResult
    public func restore(ids: Set<String>) async -> Bool {
        guard canPerform(.restore, on: ids) else { return fail(.notAllowed) }
        return await runChange(.restore, ids: ids)
    }

    /// Removes items from the trash for good. The caller passes `confirmed` once the user agreed; without it
    /// nothing is sent (plans/01 M8.2).
    @discardableResult
    public func deletePermanently(ids: Set<String>, confirmed: Bool) async -> Bool {
        guard canPerform(.deletePermanently, on: ids) else { return fail(.notAllowed) }
        guard confirmed else { return fail(.confirmationRequired) }
        return await runChange(.deletePermanently, ids: ids)
    }

    // MARK: Plumbing

    private func fail(_ reason: DriveActionError.Reason) -> Bool {
        lastError = DriveActionError(reason)
        return false
    }

    /// Runs one call, reloads on success and records a failure.
    private func run(_ call: (DriveAPI) async throws -> Void) async -> Bool {
        do {
            try await call(session.services.api.drive)
        } catch {
            return fail(Self.reason(for: error))
        }
        await reload()
        return true
    }

    private func runBulk(_ action: DriveBulkAction, ids: [String], parentID: String? = nil) async -> Bool {
        await run { api in
            var changed = 0
            for chunk in ids.chunked(Self.bulkLimit) {
                changed += try await api.bulk(action, ids: chunk, parentID: parentID)
            }
            if changed == 0 { throw NothingChanged() }
        }
    }

    /// Trash, restore and delete: email attachments go through the attachment routes, the rest through the bulk route.
    private func runChange(_ action: DriveAction, ids: Set<String>) async -> Bool {
        let chosen = rows.filter { ids.contains($0.id) }
        let attachmentIDs = chosen.filter(\.isAttachment).map(\.id)
        let itemIDs = chosen.filter { !$0.isAttachment }.map(\.id)
        let bulk: DriveBulkAction
        let attachment: DriveAttachmentAction
        switch action {
        case .trash: (bulk, attachment) = (.trash, .trash)
        case .restore: (bulk, attachment) = (.restore, .restore)
        default: (bulk, attachment) = (.delete, .delete)
        }
        return await run { api in
            var changed = 0
            for chunk in itemIDs.chunked(Self.bulkLimit) {
                changed += try await api.bulk(bulk, ids: chunk)
            }
            for chunk in attachmentIDs.chunked(Self.bulkLimit) {
                changed += try await api.attachments(attachment, ids: chunk).count
            }
            if changed == 0 { throw NothingChanged() }
        }
    }
}

private struct NothingChanged: Error {}

extension DriveBrowserModel {
    fileprivate static func reason(for error: any Error) -> DriveActionError.Reason {
        error is NothingChanged ? .nothingChanged : .failed(LoadFailure(error))
    }
}

extension Array {
    fileprivate func chunked(_ size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
