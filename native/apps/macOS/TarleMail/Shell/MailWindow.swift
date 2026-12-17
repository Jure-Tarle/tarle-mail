import SwiftUI
import TMDesign
import TMFeatures
import TMModel
import TMServerAPI

/// Sidebar, message list and reader (plans/01 section 2). The selected folder and the column layout survive a restart
/// through `@SceneStorage`; the window frame is restored by the system.
struct MailWindow: View {
    @State private var model: MailWindowModel
    @SceneStorage("mail.selection") private var storedSelection = ""
    @SceneStorage("mail.columns") private var storedColumns = "all"
    @FocusState private var focus: MailColumn?
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(AppModel.self) private var app
    /// The Drive place of the last session, shown again once the profile says the account has Drive.
    @State private var pendingDrive: DriveView?
    /// The address book was open in the last session; it comes back once the profile says the account has contacts.
    @State private var pendingContacts = false
    @AppStorage(LocalPreference.markReadKey) private var markRead = MarkReadSetting.afterOneSecond
    @AppStorage(ListPreference.showsConversationsKey) private var showsConversations = false
    @AppStorage(LocalPreference.expandsAllKey) private var expandsAll = false

    private let environment: AppEnvironment

    init(environment: AppEnvironment, drive: DriveHub, admin: AdminHub) {
        self.environment = environment
        _model = State(
            initialValue: MailWindowModel(
                environment: environment, recents: RecentSearches.makeStore(), driveHub: drive, adminHub: admin))
    }

    private var context: CommandContext {
        CommandContext(
            openCompose: { openWindow(value: $0) }, openSettings: { openSettings() },
            openMessage: { openWindow(value: $0) }, chooseFolder: { AttachmentFolderPicker.choose() })
    }

    var body: some View {
        searchableColumns
            .toolbar { MailToolbar(model: model, context: context) }
            .focusedSceneValue(model)
            .overlay(alignment: .bottom) { WindowNoticeBanner(model: model) }
            .accessibilityIdentifier("mail.window")
            .modifier(MailDialogs(model: model, context: context))
            .task(id: environment.activeSession?.id) {
                pendingDrive = DriveView(storageKey: storedSelection)
                pendingContacts = storedSelection == ContactsWorkspace.storageKey
                model.attach(to: environment.activeSession, restoring: MailSelection(storageKey: storedSelection))
            }
            .onChange(of: model.session?.features.drive, initial: true) { _, available in
                guard available == true else { return }
                model.resumeDriveTransfers()
                guard let place = pendingDrive else { return }
                pendingDrive = nil
                model.showDrive(place)
            }
            .onChange(of: model.session?.features.contacts, initial: true) { _, available in
                guard available == true, pendingContacts else { return }
                pendingContacts = false
                model.showContacts()
            }
            .onChange(of: OpenTrigger(request: app.pendingOpen, session: model.session?.id), initial: true) { openPendingMessage() }
            .onChange(of: markRead, initial: true) { _, setting in model.reader?.markReadPolicy = setting.policy }
            .onChange(of: showsConversations, initial: true) { _, shows in model.showsConversations = shows }
            .onChange(of: expandsAll, initial: true) { _, expands in model.conversation?.expandsAll = expands }
            .onChange(of: undoManager, initial: true) { _, manager in model.undoManager = manager }
            .onChange(of: model.sidebarSelection) { _, item in
                // Until the stored Drive place or the address book is back, the mail folder that opened meanwhile must not replace it.
                guard pendingDrive == nil, !pendingContacts else { return }
                switch item {
                case .mail(let selection)?: storedSelection = selection.storageKey
                case .drive(let place)?: storedSelection = place.storageKey
                case .contacts?: storedSelection = ContactsWorkspace.storageKey
                // A locked administration is not worth coming back to: the next launch opens the mail.
                case .admin?: break
                case nil: storedSelection = ""
                }
            }
            .onChange(of: model.focusRequest) { _, request in
                guard let request else { return }
                focus = request
                model.focusRequest = nil
            }
    }

    /// Shows the message a notification asked for once this window has the account it belongs to.
    private func openPendingMessage() {
        guard let request = app.pendingOpen, request.accountID == model.session?.id else { return }
        app.pendingOpen = nil
        let model = model
        Task { await model.open(emailID: request.emailID) }
    }

    private struct OpenTrigger: Hashable {
        var request: MailOpenRequest?
        var session: AccountID?
    }

    private var columns: some View {
        NavigationSplitView(columnVisibility: columnVisibility) {
            SidebarView(model: model, focus: $focus)
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 320)
        } content: {
            if let drive = model.drive {
                DriveColumn(workspace: drive, focus: $focus)
                    .navigationSplitViewColumnWidth(min: 460, ideal: 640, max: 1000)
            } else if let contacts = model.contacts {
                ContactsColumn(workspace: contacts, focus: $focus)
                    .navigationSplitViewColumnWidth(min: 420, ideal: 560, max: 900)
            } else if let admin = model.admin, let area = model.adminArea {
                AdminColumn(workspace: admin, area: area, focus: $focus)
                    .navigationSplitViewColumnWidth(min: 460, ideal: 640, max: 1000)
            } else {
                MessageListColumn(model: model, focus: $focus)
                    .navigationSplitViewColumnWidth(min: 280, ideal: 360, max: 520)
            }
        } detail: {
            if let drive = model.drive {
                DriveInspector(workspace: drive)
            } else if let contacts = model.contacts {
                ContactDetailView(workspace: contacts)
            } else if let admin = model.admin, let area = model.adminArea {
                AdminDetail(workspace: admin, area: area)
            } else {
                ReaderColumn(model: model, focus: $focus)
            }
        }
        .navigationTitle(model.title)
        .inspector(isPresented: Bindable(model).isAssistantShown) {
            MacAssistantPanel(model: model)
                .inspectorColumnWidth(min: 300, ideal: 360, max: 520)
        }
    }

    /// The search field in the title bar with its scope picker and recent searches (plans/01 M4.3).
    private var searchableColumns: some View {
        @Bindable var model = model
        return columns
            .searchable(text: searchText, isPresented: $model.isSearchPresented, placement: .toolbar, prompt: searchPrompt)
            .searchSuggestions {
                if model.showsMail, let search = model.search {
                    ForEach(search.recentSearches, id: \.self) { recent in
                        Label(recent, systemImage: "clock.arrow.circlepath")
                            .searchCompletion(recent)
                    }
                }
            }
            .searchScopes($model.searchScope) {
                if model.showsMail {
                    Text("All Mailboxes").tag(SearchScopeChoice.allMailboxes)
                    Text("This Mailbox").tag(SearchScopeChoice.currentMailbox)
                }
            }
            .onSubmit(of: .search) {
                if model.showsMail, let search = model.search { Task { await search.submit() } }
            }
            .onChange(of: model.search?.queryText) { _, _ in
                if let search = model.search { Task { await search.queryChanged() } }
            }
    }

    private var searchPrompt: Text {
        if model.drive != nil {
            Text("Search files")
        } else if model.contacts != nil {
            Text("Search contacts")
        } else if let area = model.adminArea {
            area == .mailboxes ? Text("Search mailboxes") : Text("Search users")
        } else {
            Text("Search mail")
        }
    }

    private var searchText: Binding<String> {
        Binding(
            get: {
                if let admin = model.admin, let area = model.adminArea { return Self.adminSearch(admin, area) }
                return model.drive?.searchText ?? model.contacts?.searchText ?? model.search?.queryText ?? ""
            },
            set: { text in
                if let drive = model.drive {
                    drive.updateSearch(text)
                } else if let contacts = model.contacts {
                    contacts.updateSearch(text)
                } else if let admin = model.admin, let area = model.adminArea {
                    switch area {
                    case .users: admin.users.query = text
                    case .mailboxes: admin.mailboxes.query = text
                    default: break
                    }
                } else {
                    model.search?.queryText = text
                }
            })
    }

    /// Only the users and the mailboxes have a search; the other admin areas leave the field empty.
    private static func adminSearch(_ admin: AdminWorkspace, _ area: AdminArea) -> String {
        switch area {
        case .users: admin.users.query
        case .mailboxes: admin.mailboxes.query
        default: ""
        }
    }

    private var columnVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { storedColumns == "detail" ? .detailOnly : storedColumns == "double" ? .doubleColumn : .all },
            set: { storedColumns = $0 == .detailOnly ? "detail" : $0 == .doubleColumn ? "double" : "all" })
    }
}

/// The toolbar of plans/01 section 2. The tooltip of a disabled button says why it is disabled.
struct MailToolbar: ToolbarContent {
    let model: MailWindowModel
    let context: CommandContext

    var body: some ToolbarContent {
        if model.showsMail { mailItems }
        ToolbarItem(placement: .status) {
            SyncIndicator(session: model.session)
        }
    }

    @ToolbarContentBuilder
    private var mailItems: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            commandButton("New Message", "square.and.pencil", .newMessage, id: "toolbar.new")
            commandButton("Reply", "arrowshape.turn.up.left", .reply, id: "toolbar.reply")
            commandButton("Reply All", "arrowshape.turn.up.left.2", .replyAll, id: "toolbar.replyAll")
            commandButton("Forward", "arrowshape.turn.up.right", .forward, id: "toolbar.forward")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            MailActionButton(model: model, action: .archive, identifier: "toolbar.archive")
            MailActionButton(model: model, action: .delete, identifier: "toolbar.delete")
            MailActionButton(model: model, action: .markSpam, identifier: "toolbar.spam")
            MoveMenu(model: model, identifier: "toolbar.move")
            MailActionButton(model: model, action: model.flagAction(), identifier: "toolbar.flag")
            SnoozeToolbarButton(model: model)
            notesButton
        }
        if model.session?.features.agent == true {
            ToolbarItem(placement: .primaryAction) {
                Button("Assistant", systemImage: "sparkles") { model.run(.toggleAssistant, in: context) }
                    .help(Text("Show or hide the assistant"))
                    .accessibilityIdentifier("toolbar.assistant")
            }
        }
    }

    private var notesButton: some View {
        let enabled = model.isEnabled(.toggleNotes)
        return Button("Notes", systemImage: "note.text") { model.run(.toggleNotes, in: context) }
            .disabled(!enabled)
            .help(enabled ? Text("Show or hide the notes of this conversation") : Text(verbatim: model.session?.features.extras == true
                ? ActionPresentation.explanation(of: .nothingSelected) : String(localized: "This needs a sign-in with the extras permission.")))
            .accessibilityIdentifier("toolbar.notes")
    }

    private func commandButton(_ title: LocalizedStringKey, _ symbol: String, _ command: MailCommand, id: String) -> some View {
        let enabled = model.isEnabled(command)
        let reason: LocalizedStringKey = command == .newMessage ? "No account is signed in." : "Select a message first."
        return Button(title, systemImage: symbol) { model.run(command, in: context) }
            .disabled(!enabled)
            .help(enabled ? Text(title) : Text(reason))
            .accessibilityIdentifier(id)
    }
}

private struct SyncIndicator: View {
    let session: AccountSession?

    var body: some View {
        if session?.syncStatus == .syncing {
            ProgressView()
                .controlSize(.small)
                .help("Syncing…")
                .accessibilityLabel("Syncing…")
        }
    }
}

/// The sheet of the command palette and the confirmation before messages are deleted for good.
private struct MailDialogs: ViewModifier {
    @Bindable var model: MailWindowModel
    let context: CommandContext

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $model.isPaletteShown) {
                CommandPaletteView(model: model, context: context)
            }
            .sheet(item: $model.original) { original in
                OriginalMessageSheet(model: model, original: original)
            }
            .confirmationDialog(
                "Delete these messages for good?", isPresented: confirmsDelete, titleVisibility: .visible
            ) {
                Button("Delete for Good", role: .destructive) { model.confirmPermanentDelete() }
                    .accessibilityIdentifier("action.confirmDelete")
            } message: {
                Text("Messages deleted from Trash or Drafts cannot be brought back.")
            }
    }

    private var confirmsDelete: Binding<Bool> {
        Binding(get: { model.pendingPermanentDelete != nil }, set: { if !$0 { model.pendingPermanentDelete = nil } })
    }
}
