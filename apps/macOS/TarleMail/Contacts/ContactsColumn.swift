import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// The content column while Contacts is open (plans/01 M6.6): the table of the address book of one mailbox, with the
/// states of a list that cannot be shown. Search is the search field of the window title bar.
struct ContactsColumn: View {
    @Bindable var workspace: ContactsWorkspace
    var focus: FocusState<MailColumn?>.Binding
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            if !workspace.model.canManage, workspace.model.state == .loaded, workspace.model.currentMailbox != nil {
                readOnlyNote
            }
            content
        }
        .toolbar { ContactsToolbar(workspace: workspace) }
        .modifier(ContactsDialogs(workspace: workspace))
        .accessibilityIdentifier("contacts.column")
    }

    private var readOnlyNote: some View {
        Label("Read only. You need full access to this mailbox to change contacts.", systemImage: "lock")
            .font(TMTypography.secondary)
            .foregroundStyle(TMColor.secondaryLabel)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(TMColor.secondaryBackground)
            .accessibilityIdentifier("contacts.readOnly")
    }

    @ViewBuilder
    private var content: some View {
        switch workspace.model.state {
        case .loading:
            LoadingStateView("Loading contacts…")
        case .failed(let failure):
            failureView(failure)
        case .loaded where workspace.model.contacts.isEmpty:
            if workspace.isFiltering {
                EmptyStateView(title: "No matches", systemImage: "magnifyingglass", message: "No contact fits the search.")
            } else {
                EmptyStateView(
                    title: "No contacts", systemImage: "person.crop.circle",
                    message: "People you write to and hear from are saved here.",
                    action: workspace.model.canManage ? StateAction("Add Contact") { workspace.editor = .new } : nil)
            }
        case .loaded:
            ContactsTable(workspace: workspace, focus: focus)
        }
    }

    @ViewBuilder
    private func failureView(_ failure: LoadFailure) -> some View {
        switch failure {
        case .forbidden:
            PermissionDeniedView(reason: "Your account has no access to contacts.")
        case .offline:
            EmptyStateView(
                title: "You are offline", systemImage: "wifi.slash", message: "Contacts load when the connection is back.",
                action: StateAction("Try Again") { Task { await workspace.reload() } })
        case .unauthorized:
            EmptyStateView(
                title: "Sign in again", systemImage: "key", message: "Tarle Mail no longer accepts this sign-in.",
                action: StateAction("Sign In…") { app.isAddingAccount = true })
        case .notFound, .failed:
            ErrorStateView(message: failure.message) { Task { await workspace.reload() } }
        }
    }
}

private struct ContactsTable: View {
    @Bindable var workspace: ContactsWorkspace
    var focus: FocusState<MailColumn?>.Binding

    var body: some View {
        Table(of: ContactItem.self, selection: $workspace.selectedIDs, sortOrder: $workspace.sortOrder) {
            TableColumn("Name", value: \.title, comparator: .localizedStandard) { item in
                ContactNameCell(item: item)
            }
            .width(min: 140, ideal: 200)
            TableColumn("Email", value: \.email, comparator: .localizedStandard) { item in
                Text(verbatim: item.email)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .width(min: 140, ideal: 200)
            TableColumn("Added", value: \.sourceRank) { item in
                Text(item.contact.source.map(ContactsPresentation.sourceTitle) ?? "—")
                    .foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 110)
            TableColumn("Last Contact", value: \.lastSeen) { item in
                if let seen = item.contact.lastSeenAt {
                    Text(seen, format: .dateTime.day().month(.abbreviated).year())
                        .foregroundStyle(.secondary)
                }
            }
            .width(min: 80, ideal: 110)
        } rows: {
            ForEach(workspace.items) { item in
                TableRow(item)
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            ContactMenu(workspace: workspace, ids: ids)
        } primaryAction: { ids in
            if ids.count == 1, let item = workspace.items.first(where: { $0.id == ids.first }), workspace.model.canManage, item.isStored {
                workspace.editor = .edit(item)
            }
        }
        .focused(focus, equals: .list)
        .accessibilityIdentifier("contacts.table")
    }
}

private struct ContactNameCell: View {
    let item: ContactItem

    var body: some View {
        HStack(spacing: 8) {
            AvatarView(name: item.contact.displayName, email: item.email, size: 24)
                .accessibilityHidden(true)
            Text(verbatim: item.title)
                .lineLimit(1)
            if item.isBlocked {
                Image(systemName: "nosign")
                    .foregroundStyle(TMColor.danger)
                    .accessibilityLabel("Blocked")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("contact.\(item.id)")
    }
}

/// The menu of a row and of the detail column: write, edit, block, delete.
struct ContactMenu: View {
    let workspace: ContactsWorkspace
    let ids: Set<String>
    @Environment(\.openWindow) private var openWindow

    private var items: [ContactItem] {
        workspace.items.filter { ids.contains($0.id) }
    }

    var body: some View {
        let canManage = workspace.model.canManage
        let items = items
        let blocked = items.allSatisfy(\.isBlocked)
        Button("Write Message", systemImage: "square.and.pencil") { write(items.first) }
            .disabled(items.count != 1 || blocked)
            .accessibilityIdentifier("contacts.write")
        Divider()
        Button("Edit Name…", systemImage: "pencil") { if let item = items.first { workspace.editor = .edit(item) } }
            .disabled(!canManage || items.count != 1 || items.first?.isStored != true)
            .accessibilityIdentifier("contacts.edit")
        if !items.isEmpty, blocked {
            Button("Unblock", systemImage: "checkmark.circle") { Task { await workspace.setBlocked(false, items) } }
                .disabled(!canManage)
                .accessibilityIdentifier("contacts.unblock")
        } else {
            Button("Block…", systemImage: "nosign") { workspace.pendingBlock = items }
                .disabled(!canManage || items.isEmpty)
                .accessibilityIdentifier("contacts.block")
        }
        Button("Delete…", systemImage: "trash") { workspace.pendingDelete = items }
            .disabled(!canManage || items.isEmpty || !items.allSatisfy(\.isStored))
            .accessibilityIdentifier("contacts.delete")
        if !canManage {
            Text("You need full access to this mailbox to change its contacts.")
        }
    }

    private func write(_ item: ContactItem?) {
        guard let item else { return }
        openWindow(value: ComposeRequest.writing(to: item.email, accountID: workspace.model.session.id.rawValue))
    }
}

private struct ContactsToolbar: ToolbarContent {
    let workspace: ContactsWorkspace

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            ContactsMailboxMenu(workspace: workspace)
            Button("Add Contact", systemImage: "plus") { workspace.editor = .new }
                .disabled(!workspace.model.canManage)
                .help(workspace.model.canManage ? Text("Add a contact") : Text("You need full access to this mailbox to change its contacts."))
                .accessibilityIdentifier("contacts.add")
        }
    }
}

/// Which mailbox's address book is open; only mailboxes the user may read are offered.
private struct ContactsMailboxMenu: View {
    let workspace: ContactsWorkspace

    var body: some View {
        if workspace.model.mailboxes.count > 1 {
            Menu {
                Picker(
                    "Mailbox",
                    selection: Binding(
                        get: { workspace.model.mailboxID ?? "" },
                        set: { id in Task { await workspace.select(mailbox: id) } })
                ) {
                    ForEach(workspace.model.mailboxes) { mailbox in
                        Text(verbatim: mailbox.displayName ?? mailbox.address).tag(mailbox.id)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Mailbox", systemImage: "tray.2")
            }
            .help("Choose the mailbox whose contacts to show")
            .accessibilityIdentifier("contacts.mailbox")
        }
    }
}

private struct ContactsDialogs: ViewModifier {
    @Bindable var workspace: ContactsWorkspace

    func body(content: Content) -> some View {
        content
            .sheet(item: $workspace.editor) { target in
                ContactEditorSheet(workspace: workspace, target: target)
            }
            .confirmationDialog(
                blockTitle, isPresented: Binding(get: { !workspace.pendingBlock.isEmpty }, set: { if !$0 { workspace.pendingBlock = [] } }),
                titleVisibility: .visible
            ) {
                Button("Block", role: .destructive) {
                    let items = workspace.pendingBlock
                    workspace.pendingBlock = []
                    Task { await workspace.setBlocked(true, items) }
                }
                .accessibilityIdentifier("contacts.block.confirm")
            } message: {
                Text("Mail from a blocked contact goes straight to Trash.")
            }
            .confirmationDialog(
                deleteTitle, isPresented: Binding(get: { !workspace.pendingDelete.isEmpty }, set: { if !$0 { workspace.pendingDelete = [] } }),
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    let items = workspace.pendingDelete
                    workspace.pendingDelete = []
                    Task { await workspace.delete(items) }
                }
                .accessibilityIdentifier("contacts.delete.confirm")
            }
            .alert(
                "The change failed", isPresented: Binding(get: { workspace.failureMessage != nil }, set: { if !$0 { workspace.failureMessage = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: workspace.failureMessage ?? "")
            }
    }

    private var blockTitle: LocalizedStringKey {
        workspace.pendingBlock.count == 1 ? "Block “\(workspace.pendingBlock[0].title)”?" : "Block \(workspace.pendingBlock.count) contacts?"
    }

    private var deleteTitle: LocalizedStringKey {
        workspace.pendingDelete.count == 1 ? "Delete “\(workspace.pendingDelete[0].title)”?" : "Delete \(workspace.pendingDelete.count) contacts?"
    }
}

enum ContactsPresentation {
    static func sourceTitle(_ source: Contact.Source) -> LocalizedStringKey {
        switch source {
        case .manual: "By you"
        case .inbound: "Received mail"
        case .outbound: "Sent mail"
        }
    }
}
