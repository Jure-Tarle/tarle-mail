import SwiftUI
import TMDesign
import TMFeatures
import TMModel
import TMServerAPI

/// The first column: favorites, one group per mailbox (shared ones with their permission), areas, sync status.
struct SidebarView: View {
    let model: MailWindowModel
    var focus: FocusState<MailColumn?>.Binding

    var body: some View {
        if let mailboxes = model.mailboxes {
            SidebarList(model: model, mailboxes: mailboxes, focus: focus)
        } else {
            LoadingStateView()
        }
    }
}

private struct SidebarList: View {
    let model: MailWindowModel
    let mailboxes: MailboxListModel
    var focus: FocusState<MailColumn?>.Binding
    @State private var collapsed: Set<String> = []
    @State private var nameText = ""

    var body: some View {
        List(selection: Binding(get: { model.sidebarSelection }, set: { model.selectSidebar($0) })) {
            Section("Favorites") {
                ForEach(mailboxes.favorites) { entry in
                    SidebarRow(entry: entry, model: model, mailboxes: mailboxes)
                }
            }
            ForEach(mailboxes.groups) { group in
                Section(isExpanded: expansion(of: group.id)) {
                    ForEach(group.roleFolders + group.customFolders) { entry in
                        SidebarRow(entry: entry, model: model, mailboxes: mailboxes)
                    }
                } header: {
                    GroupHeader(group: group, model: model, mailboxes: mailboxes)
                }
            }
            if let session = model.session {
                if session.features.drive { DriveSection() }
                AreasSection(features: session.features)
            }
        }
        .listStyle(.sidebar)
        .focused(focus, equals: .sidebar)
        .accessibilityIdentifier("sidebar")
        .overlay { stateOverlay }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SidebarFooter(model: model, mailboxes: mailboxes)
        }
        .alert(promptTitle, isPresented: asksForName) {
            TextField("Folder name", text: $nameText)
            Button("Cancel", role: .cancel) {}
            Button(model.folderPrompt.map(confirmTitle) ?? "") {
                if let prompt = model.folderPrompt { commit(prompt, name: nameText) }
            }
            .disabled(nameText.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .confirmationDialog(promptTitle, isPresented: asksToDelete, titleVisibility: .visible) {
            Button("Delete Folder", role: .destructive) {
                if let prompt = model.folderPrompt { commit(prompt, name: "") }
            }
        } message: {
            Text("The messages in this folder move to Trash.")
        }
        .alert("The folder action failed", isPresented: Binding(get: { model.folderFailureMessage != nil }, set: { if !$0 { model.folderFailureMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: model.folderFailureMessage ?? "")
        }
        .onChange(of: model.folderPrompt) { _, prompt in
            if case .rename(let entry)? = prompt { nameText = entry.title } else { nameText = "" }
        }
    }

    // MARK: Folder actions (plans/01 M4.2)

    private var asksForName: Binding<Bool> {
        Binding(
            get: { model.folderPrompt?.asksForName == true },
            set: { if !$0 { model.folderPrompt = nil } })
    }

    private var asksToDelete: Binding<Bool> {
        Binding(
            get: { if case .delete? = model.folderPrompt { true } else { false } },
            set: { if !$0 { model.folderPrompt = nil } })
    }

    private var promptTitle: LocalizedStringKey {
        switch model.folderPrompt {
        case .create(_, let parent?): "New Subfolder in “\(parent.title)”"
        case .create, nil: "New Folder"
        case .rename: "Rename Folder"
        case .delete(let entry): "Delete “\(entry.title)”?"
        }
    }

    private func confirmTitle(_ prompt: FolderPrompt) -> LocalizedStringKey {
        if case .rename = prompt { "Rename" } else { "Create" }
    }

    private func commit(_ prompt: FolderPrompt, name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        model.folderPrompt = nil
        Task {
            let succeeded: Bool
            switch prompt {
            case .create(let mailboxID, let parent):
                succeeded = await mailboxes.createFolder(name: name, parent: parent.map(SidebarRow.folderID), in: mailboxID)
            case .rename(let entry):
                succeeded = await mailboxes.renameFolder(SidebarRow.folderID(entry), to: name)
            case .delete(let entry):
                succeeded = await mailboxes.deleteFolder(SidebarRow.folderID(entry))
                if succeeded, model.selection == entry.selection { model.select(.allInboxes) }
            }
            model.report(folderAction: succeeded, failure: mailboxes.folderFailure)
        }
    }

    @ViewBuilder
    private var stateOverlay: some View {
        if mailboxes.groups.isEmpty {
            switch mailboxes.state {
            case .loading:
                LoadingStateView("Loading mailboxes…")
            case .empty:
                EmptyStateView(title: "No mailboxes", systemImage: "tray", message: "This account has no mailbox yet.")
            case .failed(let failure):
                failureView(failure)
            case .loaded:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private func failureView(_ failure: LoadFailure) -> some View {
        switch failure {
        case .forbidden:
            PermissionDeniedView(reason: "Your account has no access to its mailboxes.")
        default:
            ErrorStateView(message: failure.message) { Task { await mailboxes.refresh() } }
        }
    }

    private func expansion(of id: String) -> Binding<Bool> {
        Binding(
            get: { !collapsed.contains(id) },
            set: { expanded in
                if expanded { collapsed.remove(id) } else { collapsed.insert(id) }
            })
    }
}

struct SidebarRow: View {
    let entry: SidebarEntry
    let model: MailWindowModel
    let mailboxes: MailboxListModel
    @State private var isDropTarget = false

    static func folderID(_ entry: SidebarEntry) -> String {
        if case .mailbox(let id) = entry.selection { id } else { entry.id }
    }

    var body: some View {
        Label(entry.title, systemImage: symbol)
            .padding(.leading, CGFloat(entry.depth) * 14)
            .badge(entry.count?.value ?? 0)
            .tag(SidebarItem.mail(entry.selection))
            .listRowBackground(isDropTarget ? TMColor.accent.opacity(0.25) : nil)
            .dropDestination(for: DraggedMessages.self) { items, _ in
                guard case .mailbox(let id) = entry.selection else { return false }
                let ids = items.reduce(into: Set<String>()) { $0.formUnion($1.ids) }
                guard model.availability(of: .move(to: id), ids: ids).isEnabled else { return false }
                model.perform(.move(to: id), ids: ids)
                return true
            } isTargeted: { isDropTarget = $0 }
            .accessibilityIdentifier("sidebar.\(entry.id)")
            .contextMenu {
                if case .mailbox(let id) = entry.selection {
                    Button("Mark All as Read") {
                        Task {
                            let succeeded = await mailboxes.markAllRead(in: id)
                            model.report(folderAction: succeeded, failure: mailboxes.folderFailure)
                        }
                    }
                    .accessibilityIdentifier("sidebar.markAllRead")
                    Divider()
                    let canManage = mailboxes.canManageFolders(in: id)
                    Button("New Subfolder…") { model.folderPrompt = .create(mailboxID: id, parent: isUserFolder ? entry : nil) }
                        .disabled(!canManage)
                    if isUserFolder {
                        Button("Rename…") { model.folderPrompt = .rename(entry) }
                            .disabled(!canManage)
                        Button("Delete Folder…") { model.folderPrompt = .delete(entry) }
                            .disabled(!canManage)
                    }
                    if !canManage {
                        Text("Managing folders needs full access to this mailbox.")
                    }
                }
                Divider()
                Button("Refresh") { Task { await mailboxes.refresh() } }
            }
    }

    private var isUserFolder: Bool {
        entry.role == nil && !entry.id.hasPrefix("favorite:")
    }

    private var symbol: String {
        switch entry.selection {
        case .allInboxes: "tray.2"
        case .flagged: "flag"
        case .snoozed: "moon.zzz"
        case .scheduled: "clock"
        case .drafts: "doc"
        case .sent: "paperplane"
        case .mailbox:
            switch entry.role {
            case .inbox: "tray"
            case .drafts: "doc"
            case .sent: "paperplane"
            case .archive: "archivebox"
            case .junk: "xmark.bin"
            case .trash: "trash"
            case nil: "folder"
            }
        }
    }
}

private struct GroupHeader: View {
    let group: MailboxGroup
    let model: MailWindowModel
    let mailboxes: MailboxListModel

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: group.name)
            Spacer(minLength: 0)
            if group.isShared, let permission = group.permission {
                Image(systemName: permission.symbol)
                    .imageScale(.small)
                    .accessibilityHidden(true)
            }
        }
        .help(group.permission?.explanation ?? "")
        .contextMenu {
            Button("New Folder…") { model.folderPrompt = .create(mailboxID: group.id, parent: nil) }
                .disabled(!mailboxes.canManageFolders(in: group.id))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityIdentifier("sidebar.group.\(group.id)")
    }

    private var label: String {
        guard group.isShared, let permission = group.permission else { return group.name }
        return "\(group.name), \(permission.title)"
    }
}

/// The places of Drive (plans/01 M8.1); they open in the content column.
private struct DriveSection: View {
    var body: some View {
        Section("Drive") {
            ForEach(DriveView.sidebarOrder, id: \.self) { place in
                Label(String(localized: place.title), systemImage: place.symbol)
                    .tag(SidebarItem.drive(place))
                    .accessibilityIdentifier("sidebar.drive.\(place.rawValue)")
            }
        }
    }
}

private struct AreasSection: View {
    let features: AccountFeatures

    var body: some View {
        Section("Areas") {
            if features.isMailOnly {
                Text("Only mail is available with an app password.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .selectionDisabled()
                    .accessibilityIdentifier("sidebar.mailOnlyNote")
            } else {
                if features.contacts {
                    Label("Contacts", systemImage: "person.2")
                        .tag(SidebarItem.contacts)
                        .accessibilityIdentifier("sidebar.contacts")
                }
                if features.admin { area("Administration", "gearshape.2") }
            }
        }
    }

    private func area(_ title: LocalizedStringKey, _ symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .selectionDisabled()
            .disabled(true)
            .help("Available in a later version.")
    }
}

private struct SidebarFooter: View {
    @Environment(AppModel.self) private var app
    let model: MailWindowModel
    let mailboxes: MailboxListModel

    var body: some View {
        @Bindable var environment = app.environment
        VStack(alignment: .leading, spacing: 6) {
            if model.session?.needsSignIn == true {
                HStack {
                    Label("Sign in again", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                    Spacer(minLength: 0)
                    Button("Sign In…") { app.isAddingAccount = true }
                        .controlSize(.small)
                }
                .accessibilityIdentifier("sidebar.signInAgain")
            }
            HStack(spacing: 6) {
                if mailboxes.syncStatus == .syncing {
                    ProgressView().controlSize(.small)
                }
                Text(verbatim: mailboxes.statusText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("sidebar.syncStatus")
                Spacer(minLength: 0)
                if let outbox = model.outbox {
                    OutboxButton(model: outbox)
                }
                Menu {
                    Picker("Account", selection: $environment.activeAccountID) {
                        ForEach(app.environment.sessions) { session in
                            Text(verbatim: session.account.email).tag(Optional(session.id))
                        }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Button("Add Account…") { app.isAddingAccount = true }
                } label: {
                    Image(systemName: "person.crop.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Switch account")
                .accessibilityLabel("Account")
                .accessibilityIdentifier("sidebar.accountMenu")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }
}
