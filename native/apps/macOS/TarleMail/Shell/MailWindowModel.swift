import Foundation
import Observation
import TMFeatures
import TMMailContent
import TMModel
import TMServerAPI

/// The three columns of the main window, for the keyboard (plans/01 section 2).
enum MailColumn: Hashable {
    case sidebar, list, reader
}

/// What the sidebar selects: a mail folder or a Drive place.
enum SidebarItem: Hashable {
    case mail(MailSelection)
    case drive(DriveView)
    case contacts
    case admin(AdminArea)
}

/// What the search looks at: the open folder or every mailbox (plans/01 M4.3).
enum SearchScopeChoice: Hashable {
    case currentMailbox, allMailboxes
}

/// What one main window shows: the sidebar of the active account, the list of the selected folder and the reader.
/// Every window has its own, so two windows can show different folders of the same account.
@MainActor
@Observable
final class MailWindowModel {
    let environment: AppEnvironment
    private(set) var session: AccountSession?
    private(set) var mailboxes: MailboxListModel?
    private(set) var list: MessageListModel?
    private(set) var reader: ReaderModel?
    /// The thread of the open message: the other messages and which of them are expanded (plans/01 M3.3).
    private(set) var conversation: ConversationReaderModel?
    private(set) var search: SearchModel?
    private(set) var outbox: OutboxModel?
    private(set) var selection: MailSelection?
    /// The Drive place shown instead of the mail columns, and what the window shows of Drive.
    private(set) var drivePlace: DriveView?
    private(set) var drive: DriveWorkspace?
    /// The address book shown instead of the mail columns (plans/01 M6.6).
    private(set) var contacts: ContactsWorkspace?
    /// The administration shown instead of the mail columns (plans/01 M9), and the area of it that is open.
    private(set) var admin: AdminWorkspace?
    private(set) var adminArea: AdminArea?
    /// The reminders that came due without a reply, for the section on top of All Inboxes (plans/01 M6.2).
    private(set) var followUps: DueFollowUpsModel?
    /// What the last Tarle Mail extra did (snooze, reminder, unsubscribe): a banner at the bottom, with an optional Undo.
    var notice: WindowNotice?
    /// The date picker popover of the Snooze menu is open.
    var isPickingSnoozeDate = false
    /// The rows the date picker snoozes; nil means the selection.
    var snoozeTargetIDs: Set<String>?
    /// The notes inspector of the reader is open (plans/01 M6.4). It and the assistant share the inspector side.
    var isNotesShown = false {
        didSet { if isNotesShown { isAssistantShown = false } }
    }
    /// The assistant column is open (plans/06 M10).
    var isAssistantShown = false {
        didSet {
            if isAssistantShown {
                isNotesShown = false
                makeAssistant()
            }
        }
    }
    /// The assistant of the account; kept while the column is hidden so the conversation stays.
    private(set) var assistant: AgentChatModel?
    private(set) var dictation: DictationModel?
    /// The list shows one row per conversation (View > Show Conversations, plans/01 M3.2).
    var showsConversations = false {
        didSet {
            guard showsConversations != oldValue, let list else { return }
            let groups = showsConversations
            Task { await list.setGroupsConversations(groups) }
        }
    }
    /// The raw source of a message, shown in a sheet (Message > View Original).
    var original: OriginalMessage?
    /// A window that shows one message (Open in New Window) has no list: this is the message it opened.
    private(set) var pinnedEmailID: String?
    @ObservationIgnored var originalTask: Task<Void, Never>?
    /// Set by the menu; the window moves the keyboard focus and clears it.
    var focusRequest: MailColumn?
    var isSearchPresented = false
    var searchScope = SearchScopeChoice.allMailboxes {
        didSet { applySearchScope() }
    }
    /// The message selected in the search results.
    var searchSelection: String?
    var isPaletteShown = false
    var folderPrompt: FolderPrompt?
    /// Why the last folder action failed, for the alert of the sidebar.
    var folderFailureMessage: String?
    /// Messages waiting for the confirmation to be deleted for good.
    var pendingPermanentDelete: Set<String>?
    /// The window's undo manager; the actions register their reversal there, so Edit > Undo and ⌘Z work.
    @ObservationIgnored var undoManager: UndoManager?
    @ObservationIgnored private let recents: any RecentSearchStore
    @ObservationIgnored private let driveHub: DriveHub?
    @ObservationIgnored private let adminHub: AdminHub?

    @ObservationIgnored private var listTask: Task<Void, Never>?
    @ObservationIgnored private var mailboxesTask: Task<Void, Never>?
    @ObservationIgnored var noticeTask: Task<Void, Never>?

    init(
        environment: AppEnvironment, recents: any RecentSearchStore = InMemoryRecentSearchStore(), driveHub: DriveHub? = nil,
        adminHub: AdminHub? = nil
    ) {
        self.environment = environment
        self.recents = recents
        self.driveHub = driveHub
        self.adminHub = adminHub
    }

    /// The mail columns are shown: no Drive place, no address book, no administration.
    var showsMail: Bool { drivePlace == nil && contacts == nil && adminArea == nil }

    /// The administration of the account of this window; its sidebar section decides whether the account sees it.
    var adminWorkspace: AdminWorkspace? { session.flatMap { adminHub?.workspace(for: $0) } }

    /// The title of the selected folder, for the window title.
    var title: String {
        if let drivePlace { return String(localized: drivePlace.title) }
        if contacts != nil { return String(localized: "Contacts") }
        if let adminArea { return adminArea.plainTitle }
        guard let selection, let mailboxes else { return String(localized: "Tarle Mail") }
        let entries = mailboxes.favorites + mailboxes.groups.flatMap { $0.roleFolders + $0.customFolders }
        return entries.first { $0.selection == selection }?.title ?? String(localized: "Tarle Mail")
    }

    /// Follows the active account: builds its models, or clears them when no account is left.
    func attach(to session: AccountSession?, restoring stored: MailSelection?) {
        guard session?.id != self.session?.id else { return }
        detach()
        guard let session else { return }
        self.session = session
        let mailboxes = MailboxListModel(session: session)
        self.mailboxes = mailboxes
        makeReader(for: session)
        followUps = DueFollowUpsModel(session: session)
        search = SearchModel(session: session, scope: .allMailboxes, recents: recents)
        outbox = OutboxModel(session: session)
        mailboxesTask = Task { await mailboxes.start() }
        select(stored ?? .allInboxes)
    }

    private func makeAssistant() {
        guard assistant == nil, let session, session.features.agent else { return }
        let mailboxes = session.profile?.mailboxes ?? []
        let mailbox = mailboxes.first(where: \.isPrimary) ?? mailboxes.first
        assistant = AgentChatModel(api: session.services.api.agent, mailboxID: mailbox?.id ?? "", currentMessageID: openEmailID)
        dictation = DictationModel(api: session.services.api.agent)
    }

    private func makeReader(for session: AccountSession) {
        let reader = ReaderModel(
            session: session, markReadPolicy: LocalPreference.markRead().policy, linkPolicy: LinkPolicy(allowsCalls: false),
            imageScheme: ReaderModel.imageScheme)
        self.reader = reader
        conversation = ConversationReaderModel(
            primary: reader, expandsAll: UserDefaults.standard.bool(forKey: LocalPreference.expandsAllKey))
    }

    /// The model of a window that shows one message: the reader and nothing else, with `emailID` always open.
    func attachMessage(_ emailID: String, to session: AccountSession) {
        guard self.session == nil else { return }
        self.session = session
        makeReader(for: session)
        pinnedEmailID = emailID
    }

    var sidebarSelection: SidebarItem? {
        if let drivePlace { return .drive(drivePlace) }
        if contacts != nil { return .contacts }
        if let adminArea { return .admin(adminArea) }
        return selection.map(SidebarItem.mail)
    }

    func selectSidebar(_ item: SidebarItem?) {
        switch item {
        case .drive(let place)?:
            leaveContacts()
            showDrive(place)
        case .contacts?:
            showContacts()
        case .admin(let area)?:
            showAdmin(area)
        case .mail(let selection)?:
            leaveDrive()
            leaveContacts()
            leaveAdmin()
            select(selection)
        case nil:
            leaveDrive()
            leaveContacts()
            leaveAdmin()
            select(nil)
        }
    }

    /// Brings the saved upload queue of the account back to life, whichever part of the app is open.
    func resumeDriveTransfers() {
        guard let session, session.features.drive, let driveHub else { return }
        _ = driveHub.transfers(for: session)
    }

    /// Shows a Drive place in the content column. Does nothing for an account without Drive.
    func showDrive(_ place: DriveView) {
        guard let session, session.features.drive, let driveHub else { return }
        leaveAdmin()
        drivePlace = place
        if let drive, drive.session === session {
            drive.show(place)
        } else {
            drive?.stop()
            drive = DriveWorkspace(session: session, transfers: driveHub.transfers(for: session), view: place)
        }
    }

    private func leaveDrive() {
        drive?.stop()
        drive = nil
        drivePlace = nil
    }

    /// Shows the address book in the content column. Does nothing for an account without the contacts scope.
    func showContacts() {
        guard let session, session.features.contacts else { return }
        leaveDrive()
        leaveAdmin()
        guard contacts == nil else { return }
        contacts = ContactsWorkspace(session: session)
    }

    private func leaveContacts() {
        contacts?.stop()
        contacts = nil
    }

    /// Shows an area of the administration in the content column. The area decides what the account may see: an account
    /// that is no admin gets the "no access" state, a locked administration asks for password and code.
    func showAdmin(_ area: AdminArea) {
        guard let session, let adminHub else { return }
        leaveDrive()
        leaveContacts()
        admin = adminHub.workspace(for: session)
        adminArea = area
        admin?.open()
    }

    private func leaveAdmin() {
        admin = nil
        adminArea = nil
    }

    func select(_ selection: MailSelection?) {
        guard selection != self.selection || list == nil else { return }
        listTask?.cancel()
        list?.stop()
        reader?.close()
        self.selection = selection
        applySearchScope()
        guard let session, let selection else {
            list = nil
            return
        }
        let list = MessageListModel(session: session, selection: selection, groupsConversations: showsConversations)
        self.list = list
        listTask = Task { await list.start() }
    }

    /// Shows the conversation of a notification: the folder the message is in, with the message selected. Returns
    /// false when the message is not in the cache or its row does not show up in the first page of the folder.
    @discardableResult
    func open(emailID: String) async -> Bool {
        guard let session, let email = try? await session.services.store.email(id: emailID) else { return false }
        let folder = email.mailboxIds.sorted().first { id in
            if case .role(_, .inbox)? = MailboxRef(encoded: id) { true } else { false }
        } ?? email.mailboxIds.sorted().first
        guard let folder else { return false }
        leaveDrive()
        leaveContacts()
        leaveAdmin()
        isSearchPresented = false
        select(.mailbox(folder))
        for _ in 0..<50 {
            if let list, list.rows.contains(where: { $0.id == emailID }) {
                list.selectedIDs = [emailID]
                focusRequest = .list
                return true
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// "Get all new mail": a sync pass of the account.
    func fetchAll() {
        guard let mailboxes else { return }
        Task { await mailboxes.refresh() }
    }

    private func detach() {
        leaveDrive()
        leaveContacts()
        leaveAdmin()
        noticeTask?.cancel()
        followUps = nil
        notice = nil
        isNotesShown = false
        isAssistantShown = false
        dictation?.cancel()
        assistant = nil
        dictation = nil
        listTask?.cancel()
        mailboxesTask?.cancel()
        list?.stop()
        mailboxes?.stop()
        reader?.close()
        conversation?.close()
        originalTask?.cancel()
        original = nil
        pinnedEmailID = nil
        list = nil
        mailboxes = nil
        reader = nil
        conversation = nil
        search = nil
        outbox = nil
        selection = nil
        session = nil
    }

    // MARK: Opened message

    /// Typing in the search field replaces the list with the results.
    var isSearching: Bool {
        guard let search else { return false }
        return !search.queryText.isEmpty
    }

    /// The message the reader shows: the one selected row of the list, or the selected search result.
    var openEmailID: String? {
        if let pinnedEmailID { return pinnedEmailID }
        if !showsMail { return nil }
        if isSearching { return searchSelection }
        guard let list, list.selectedIDs.count == 1 else { return nil }
        return list.selectedIDs.first
    }

    var selectedCount: Int {
        isSearching ? (searchSelection == nil ? 0 : 1) : (list?.selectedIDs.count ?? 0)
    }

    // MARK: Search

    /// The scope the picker means: "current mailbox" is the open folder, or everything while a unified view is open.
    var currentSearchScope: SearchScope {
        if searchScope == .currentMailbox, case .mailbox(let id)? = selection { return .mailbox(id) }
        return .allMailboxes
    }

    private func applySearchScope() {
        search?.scope = currentSearchScope
        if isSearching, let search { Task { await search.queryChanged() } }
    }

    func beginSearch(_ text: String = "") {
        isSearchPresented = true
        search?.queryText = text
        if let search { Task { await search.submit() } }
    }

    // MARK: Composing

    func composeRequest(_ kind: ComposeRequest.Kind) -> ComposeRequest? {
        guard let session else { return nil }
        if kind == .new { return .new(accountID: session.id.rawValue) }
        guard let id = activeEmailID else { return nil }
        return .answering(kind, emailID: id, accountID: session.id.rawValue)
    }

    // MARK: Actions (plans/01 M4.1)

    func availability(of action: MailAction, ids: Set<String>? = nil) -> ActionAvailability {
        guard let list, !isSearching, showsMail else {
            return .disabled(isSearching ? .notAvailableHere : .nothingSelected)
        }
        return list.availability(of: action, ids: ids)
    }

    /// Reading state the menu offers: "Mark as Read" while a selected message is unread, else "Mark as Unread".
    func readAction(ids: Set<String>? = nil) -> MailAction {
        .setRead(rows(of: ids).contains { $0.isUnread })
    }

    func flagAction(ids: Set<String>? = nil) -> MailAction {
        .setFlagged(rows(of: ids).contains { !$0.isFlagged })
    }

    func rows(of ids: Set<String>?) -> [MessageRow] {
        guard let list else { return [] }
        let wanted = ids ?? list.selectedIDs
        return list.rows.filter { wanted.contains($0.id) }
    }

    /// The folders of the mailbox the selected messages are in, for "Move to".
    func moveTargets(ids: Set<String>? = nil) -> [SidebarEntry] {
        guard let mailboxes else { return [] }
        let owners = Set(rows(of: ids).compactMap {
            $0.mailboxId.flatMap(MailboxRef.init(encoded:))?.ownerMailboxId
        })
        guard owners.count == 1, let owner = owners.first, let group = mailboxes.groups.first(where: { $0.id == owner }) else {
            return []
        }
        return (group.roleFolders + group.customFolders).filter { entry in
            if case .mailbox = entry.selection { true } else { false }
        }
    }

    /// Runs `action` on `ids` (the selection by default). A delete from Trash or Drafts waits for the confirmation.
    func perform(_ action: MailAction, ids: Set<String>? = nil, confirmed: Bool = false) {
        guard let list else { return }
        let wanted = ids ?? list.selectedIDs
        guard list.availability(of: action, ids: wanted).isEnabled else { return }
        if action == .delete, !confirmed, list.deleteIsPermanent(ids: wanted) {
            pendingPermanentDelete = wanted
            return
        }
        let origins = list.rows.filter { wanted.contains($0.id) }.map(Origin.init)
        let permanent = action == .delete && list.deleteIsPermanent(ids: wanted)
        let follower = removesRows(action) ? neighbor(of: wanted, in: list) : nil
        Task {
            await list.perform(action, ids: wanted)
            if let follower, list.rows.contains(where: { $0.id == follower }), list.selectedIDs.isEmpty {
                list.selectedIDs = [follower]
            }
            if !permanent { registerUndo(of: action, origins: origins) }
        }
    }

    func confirmPermanentDelete() {
        guard let ids = pendingPermanentDelete else { return }
        pendingPermanentDelete = nil
        perform(.delete, ids: ids, confirmed: true)
    }

    private func removesRows(_ action: MailAction) -> Bool {
        switch action {
        case .archive, .delete, .markSpam, .notSpam, .move: true
        case .setFlagged, .setRead: false
        }
    }

    /// The row to select after the selected ones are gone: the next below, else the previous above.
    private func neighbor(of ids: Set<String>, in list: MessageListModel) -> String? {
        let rows = list.rows
        guard let last = rows.lastIndex(where: { ids.contains($0.id) }) else { return nil }
        if let next = rows[(last + 1)...].first(where: { !ids.contains($0.id) }) { return next.id }
        return rows[..<last].last(where: { !ids.contains($0.id) })?.id
    }

    // MARK: Undo

    struct Origin: Equatable {
        var id: String
        var mailboxId: String?
        var wasUnread: Bool
        var wasFlagged: Bool

        init(_ row: MessageRow) {
            id = row.id
            mailboxId = row.mailboxId
            wasUnread = row.isUnread
            wasFlagged = row.isFlagged
        }
    }

    /// The reversal is a new queued change, not a cancelled one: the outbox cannot take back a move that already went
    /// out, and an inverse change is right in both cases.
    private func registerUndo(of action: MailAction, origins: [Origin]) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { target in
            Task { @MainActor in await target.reverse(action, origins) }
        }
        undoManager.setActionName(ActionPresentation.undoName(for: action))
    }

    func reverse(_ action: MailAction, _ origins: [Origin]) async {
        guard let session else { return }
        let outbox = session.services.outbox
        do {
            for origin in origins {
                switch action {
                case .archive, .delete, .markSpam, .notSpam, .move:
                    guard let original = origin.mailboxId,
                        let current = try await session.services.store.email(id: origin.id)?.mailboxIds.sorted().first,
                        current != original
                    else { continue }
                    try await outbox.move(emailId: origin.id, from: current, to: original)
                case .setFlagged(let flagged):
                    guard origin.wasFlagged != flagged else { continue }
                    try await outbox.setKeywords(
                        emailId: origin.id, add: flagged ? [] : [.flagged], remove: flagged ? [.flagged] : [])
                case .setRead(let read):
                    guard origin.wasUnread == read else { continue }
                    try await outbox.setKeywords(emailId: origin.id, add: read ? [] : [.seen], remove: read ? [.seen] : [])
                }
            }
        } catch {
            return
        }
        session.notifyChanged()
        // The list holds back arrivals while rows are selected; a message that comes back is not an arrival.
        await list?.showNewMail()
        let restored = Set(origins.map(\.id))
        if let list, restored.isSubset(of: Set(list.rows.map(\.id))) { list.selectedIDs = restored }
    }
}

extension MailSelection {
    /// The form kept in `@SceneStorage`.
    var storageKey: String {
        switch self {
        case .allInboxes: "allInboxes"
        case .flagged: "flagged"
        case .snoozed: "snoozed"
        case .scheduled: "scheduled"
        case .drafts: "drafts"
        case .sent: "sent"
        case .mailbox(let id): "mailbox:\(id)"
        }
    }

    init?(storageKey: String) {
        switch storageKey {
        case "allInboxes": self = .allInboxes
        case "flagged": self = .flagged
        case "snoozed": self = .snoozed
        case "scheduled": self = .scheduled
        case "drafts": self = .drafts
        case "sent": self = .sent
        default:
            guard storageKey.hasPrefix("mailbox:"), storageKey.count > "mailbox:".count else { return nil }
            self = .mailbox(String(storageKey.dropFirst("mailbox:".count)))
        }
    }
}
