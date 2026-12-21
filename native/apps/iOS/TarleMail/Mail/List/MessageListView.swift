import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// The messages of one mailbox or unified view: pull to refresh, paging at the end, a pill for new mail instead of
/// jumping, an offline banner, and actions that fail visibly.
struct MessageListView: View {
    let session: AccountSession
    let selection: MailSelection
    let style: MailRowStyle
    @Environment(AppRouter.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @Environment(ComposeCoordinator.self) private var composer
    @Environment(LocalPreferences.self) private var preferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: MessageListModel
    @State private var folderName: String?
    @State private var editMode: EditMode = .inactive
    @State private var isMoving = false
    @State private var confirmsPermanentDelete = false
    @State private var snoozing: MessageRow?
    @State private var followUps: DueFollowUpsModel

    init(session: AccountSession, selection: MailSelection, style: MailRowStyle) {
        self.session = session
        self.selection = selection
        self.style = style
        _model = State(initialValue: MessageListModel(session: session, selection: selection))
        _followUps = State(initialValue: DueFollowUpsModel(session: session))
    }

    /// The due follow-ups sit on top of All Inboxes, for accounts that have the extras.
    private var showsFollowUps: Bool { selection == .allInboxes && session.features.extras }

    var body: some View {
        content
            .mailSearch(session: session, selection: selection, list: model)
            .navigationTitle(isEditing ? selectionTitle : title)
            .navigationBarTitleDisplayMode(.inline)
            // Only a change of the filter switches the subtitle on or off (the list is read again then anyway).
            .modifier(FilterSubtitle(text: filterSubtitle))
            .environment(\.editMode, $editMode)
            .toolbar { toolbar }
            // The edit bar takes the place of the tab bar, as in Mail.
            .toolbarVisibility(isEditing ? .hidden : .automatic, for: .tabBar)
            .sheet(isPresented: $isMoving) {
                MoveToFolderSheet(session: session, model: model) { target in
                    run(.move(to: target))
                }
            }
            .sheet(item: $snoozing) { row in
                SnoozeSheet { date in
                    Task {
                        await SnoozeRunner.snooze([row.id], until: date, session: session, toasts: toasts)
                        await model.reload()
                    }
                }
            }
            .confirmationDialog("Delete permanently?", isPresented: $confirmsPermanentDelete, titleVisibility: .visible) {
                Button("Delete Permanently", role: .destructive) { run(.delete) }
            } message: {
                Text("These messages cannot be restored.")
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if model.isOffline {
                    OfflineBanner(detail: "Showing messages saved on this device.")
                }
            }
            .overlay(alignment: .top) {
                if model.newMailCount > 0 {
                    newMailPill
                }
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy, value: model.newMailCount)
            .alert(
                "Action failed", isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.dismissError() } })
            ) {
                Button("OK") { model.dismissError() }
            } message: {
                Text(verbatim: model.lastError.map { $0.isForbidden ? LoadFailure.forbidden.userMessage : $0.message } ?? "")
            }
            .task {
                if case .mailbox(let id) = selection {
                    folderName = try? await session.services.store.mailboxes().first { $0.id == id }?.name
                }
                await model.setGroupsConversations(preferences.showsConversations)
                await model.start()
            }
            .onChange(of: preferences.showsConversations) { _, groups in
                Task { await model.setGroupsConversations(groups) }
            }
            .task {
                if showsFollowUps { await followUps.load() }
            }
            .onDisappear {
                model.stop()
            }
            .onChange(of: model.rows.map(\.id)) { _, ids in
                router.siblingIDs = ids
            }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            LoadingStateView("Loading messages…")
        case .empty:
            switch model.filter {
            case .unread:
                EmptyStateView(
                    title: "No unread messages", systemImage: "envelope.open", message: "Everything here has been read.",
                    action: StateAction("Show All Messages") { setFilter(nil) })
            case .flagged:
                EmptyStateView(
                    title: "No flagged messages", systemImage: "flag", message: "No message here is flagged.",
                    action: StateAction("Show All Messages") { setFilter(nil) })
            case nil:
                EmptyStateView(title: "No messages", systemImage: "tray", message: "New mail shows up here.")
            }
        case .failed(let failure):
            LoadFailureView(failure: failure) { Task { await model.reload() } }
        case .loaded:
            list
        }
    }

    @ViewBuilder
    private var list: some View {
        @Bindable var router = router
        @Bindable var model = model
        if isEditing {
            decorated(List(selection: $model.selectedIDs) { rows })
        } else if style == .select {
            decorated(List(selection: $router.emailID) { rows })
        } else {
            decorated(List { rows })
        }
    }

    @ViewBuilder
    private var rows: some View {
        if model.isShowingSearchResults {
            Section {
                messageRows
            } header: {
                searchHeader
            }
        } else {
            if showsFollowUps, !isEditing {
                DueFollowUpsSection(model: followUps, style: style)
            }
            messageRows
        }
    }

    @ViewBuilder
    private var messageRows: some View {
        ForEach(model.rows) { row in
            rowView(row)
                .modifier(MessageRowActions(model: model, row: row, onSnooze: { snoozing = $0 }) {
                    composer.open(.reply($0.id), in: model.session, writesWithAI: true)
                })
                .onAppear {
                    if row.id == model.rows.last?.id { Task { await model.loadOlder() } }
                }
        }
        if model.isLoadingOlder {
            ProgressView()
                .frame(maxWidth: .infinity)
                .listRowSeparator(.hidden)
        } else if let failure = model.olderFailure {
            Button("Could not load older messages. \(failure.userMessage) Try Again") {
                Task { await model.loadOlder() }
            }
            .font(TMTypography.secondary)
        }
    }

    private func decorated(_ list: some View) -> some View {
        list
            .listStyle(.plain)
            .refreshable {
                await session.refresh()
                await model.reload()
                if showsFollowUps { await followUps.load() }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y > geometry.contentInsets.top + 60
            } action: { _, awayFromTop in
                model.holdsNewMail = awayFromTop
            }
            .accessibilityIdentifier("message-list")
    }

    @ViewBuilder
    private func rowView(_ row: MessageRow) -> some View {
        let content = MessageRowView(
            email: row.email, showsRecipient: selection == .sent || selection == .drafts, threadCount: row.threadCount,
            showsChevron: style == .push)
        switch style {
        case .push:
            // The list's own chevron would stay put while the row slides on a swipe; the row draws it by the time.
            NavigationLink(value: MailRoute.message(row.id)) { content }
                .navigationLinkIndicatorVisibility(.hidden)
                .tag(row.id)
                .accessibilityIdentifier("message-\(row.id)")
        case .select:
            content
                .tag(row.id)
                .accessibilityIdentifier("message-\(row.id)")
        }
    }

    // MARK: Edit mode

    private var isEditing: Bool { editMode.isEditing }

    private func toggleEditing() {
        withAnimation(reduceMotion ? nil : .default) { editMode = isEditing ? .inactive : .active }
        model.selectedIDs = []
    }

    private var allSelected: Bool {
        !model.rows.isEmpty && Set(model.rows.map(\.id)).isSubset(of: model.selectedIDs)
    }

    /// Select All, or Deselect All once everything listed is selected, as in Mail.
    private var selectAllButton: some View {
        Button(allSelected ? "Deselect All" : "Select All") {
            model.selectedIDs = allSelected ? [] : Set(model.rows.map(\.id))
        }
        .disabled(model.rows.isEmpty)
        .accessibilityIdentifier("select-all")
    }

    /// The header of the search results, like the section headers of Photos or Notes: how many there are, and Select
    /// (in the edit mode Select All and Done). The navigation bar hides its buttons while the search field is active,
    /// so the results carry their own way into the edit bar.
    private var searchHeader: some View {
        HStack(spacing: 16) {
            Text("\(model.rows.count) results")
            Spacer()
            if !model.rows.isEmpty {
                if isEditing { selectAllButton }
                Button(isEditing ? "Done" : "Select") { toggleEditing() }
                    .fontWeight(isEditing ? .semibold : .regular)
                    .accessibilityIdentifier("search-select")
            }
        }
        .buttonStyle(.borderless)
        .textCase(nil)
    }

    private var selectionTitle: String {
        model.selectedIDs.isEmpty ? String(localized: "Select Messages") : String(localized: "\(model.selectedIDs.count) selected")
    }

    private func run(_ action: MailAction) {
        let ids = model.selectedIDs
        Task {
            await MailActionRunner.run(action, ids: ids, model: model, toasts: toasts)
            model.selectedIDs = []
        }
    }

    private var showsConversations: Binding<Bool> {
        Binding(get: { preferences.showsConversations }, set: { preferences.showsConversations = $0 })
    }

    /// Snoozed and Scheduled come from the server as they are and are never grouped.
    private var showsMoreMenu: Bool { selection != .snoozed && selection != .scheduled }

    private var selectedRows: [MessageRow] { model.rows.filter { model.selectedIDs.contains($0.id) } }

    private func can(_ action: MailAction) -> Bool {
        model.availability(of: action).isEnabled
    }

    /// Under the title while a filter is on, like "Filtered by" in Mail.
    private var filterSubtitle: Text? {
        switch model.filter {
        case .unread: Text("Only Unread")
        case .flagged: Text("Only Flagged")
        case nil: nil
        }
    }

    private func setFilter(_ filter: MessageListFilter?) {
        Task { await model.setFilter(filter) }
    }

    /// The filter of the list, like the filter button of Mail: all, only unread or only flagged messages. The symbol is
    /// filled while a filter is on.
    private var filterMenu: some View {
        Menu {
            Picker(
                "Filter",
                selection: Binding(get: { model.filter }, set: { setFilter($0) })
            ) {
                Label("All Messages", systemImage: "tray").tag(MessageListFilter?.none)
                Label("Unread", systemImage: "envelope.badge").tag(MessageListFilter?.some(.unread))
                Label("Flagged", systemImage: "flag").tag(MessageListFilter?.some(.flagged))
            }
            .pickerStyle(.inline)
        } label: {
            Label(
                "Filter",
                systemImage: model.filter == nil
                    ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityValue(filterSubtitle ?? Text("Off"))
        .accessibilityIdentifier("list-filter")
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if !isEditing, session.features.agent {
            ToolbarItem(placement: .topBarTrailing) {
                AssistantButton()
            }
        }
        if !isEditing, model.canFilter {
            ToolbarItem(placement: .topBarTrailing) {
                filterMenu
            }
        }
        if !isEditing, showsMoreMenu {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Toggle(isOn: showsConversations) {
                        Label("Show Conversations", systemImage: "bubble.left.and.bubble.right")
                    }
                    .accessibilityIdentifier("list-conversations")
                    if case .mailbox(let mailboxId) = selection {
                        Button {
                            Task {
                                let folders = MailboxListModel(session: session)
                                if await folders.markAllRead(in: mailboxId) {
                                    toasts.show(Toast(message: String(localized: "All messages marked as read")))
                                }
                                await model.reload()
                            }
                        } label: {
                            Label("Mark All as Read", systemImage: "envelope.open")
                        }
                        .accessibilityIdentifier("mark-all-read")
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .accessibilityIdentifier("list-more")
            }
        }
        if isEditing {
            ToolbarItem(placement: .topBarLeading) {
                selectAllButton
            }
        }
        if model.state == .loaded {
            ToolbarItem(placement: .topBarTrailing) {
                Button(isEditing ? "Done" : "Select") { toggleEditing() }
                    .accessibilityIdentifier("select-button")
            }
        }
        if isEditing {
            ToolbarItemGroup(placement: .bottomBar) {
                Button {
                    run(.archive)
                } label: {
                    Label("Archive", systemImage: "archivebox")
                }
                .disabled(!can(.archive))
                .accessibilityIdentifier("bar-archive")
                Spacer()
                Button {
                    if model.deleteIsPermanent() { confirmsPermanentDelete = true } else { run(.delete) }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(!can(.delete))
                .accessibilityIdentifier("bar-delete")
                Spacer()
                Button {
                    isMoving = true
                } label: {
                    Label("Move", systemImage: "folder")
                }
                .disabled(model.selectedIDs.isEmpty || !canMoveSomewhere)
                .accessibilityIdentifier("bar-move")
                Spacer()
                let flags = !selectedRows.allSatisfy(\.isFlagged)
                Button {
                    run(.setFlagged(flags))
                } label: {
                    Label(flags ? "Flag" : "Remove Flag", systemImage: flags ? "flag" : "flag.slash")
                }
                .disabled(!can(.setFlagged(flags)))
                .accessibilityIdentifier("bar-flag")
                Spacer()
                let reads = selectedRows.contains(where: \.isUnread)
                Button {
                    run(.setRead(reads))
                } label: {
                    Label(
                        reads ? "Mark as Read" : "Mark as Unread", systemImage: reads ? "envelope.open" : "envelope.badge")
                }
                .disabled(!can(.setRead(reads)))
                .accessibilityIdentifier("bar-read")
            }
        } else if style == .select {
            ToolbarItem(placement: .primaryAction) {
                ComposeButton(session: session)
            }
        }
    }

    /// Move needs a move right on every selected message; the target list narrows it to the mailbox they are in.
    private var canMoveSomewhere: Bool {
        !selectedRows.isEmpty && selectedRows.allSatisfy { $0.capabilities.canMove && $0.mailboxId != nil && !$0.isServerBacked }
    }

    private var newMailPill: some View {
        Button {
            Task { await model.showNewMail() }
        } label: {
            Label("\(model.newMailCount) new messages", systemImage: "arrow.up")
                .font(TMTypography.banner.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(TMColor.accent, in: Capsule())
                .foregroundStyle(TMColor.onAccent)
        }
        .padding(.top, 8)
        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
        .accessibilityIdentifier("new-mail-pill")
    }

    private var title: String {
        switch selection {
        case .allInboxes: String(localized: "All Inboxes")
        case .flagged: String(localized: "Flagged")
        case .snoozed: String(localized: "Snoozed")
        case .scheduled: String(localized: "Scheduled")
        case .drafts: String(localized: "Drafts")
        case .sent: String(localized: "Sent")
        case .mailbox(let id):
            if case .role(_, let role)? = MailboxRef(encoded: id) {
                Self.title(of: role)
            } else {
                folderName ?? String(localized: "Mailbox")
            }
        }
    }

    private static func title(of role: SystemRole) -> String {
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

/// The subtitle of a filtered list. Without a filter there is none at all: even an empty subtitle takes room from the
/// title of the bar.
private struct FilterSubtitle: ViewModifier {
    let text: Text?

    func body(content: Content) -> some View {
        if let text {
            content.navigationSubtitle(text)
        } else {
            content
        }
    }
}
