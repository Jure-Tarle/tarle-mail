import SwiftUI
import TMDesign
import TMFeatures
import TMModel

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

    var body: some View {
        List(selection: Binding(get: { model.selection }, set: { model.select($0) })) {
            Section("Favorites") {
                ForEach(mailboxes.favorites) { entry in
                    SidebarRow(entry: entry, mailboxes: mailboxes)
                }
            }
            ForEach(mailboxes.groups) { group in
                Section(isExpanded: expansion(of: group.id)) {
                    ForEach(group.roleFolders + group.customFolders) { entry in
                        SidebarRow(entry: entry, mailboxes: mailboxes)
                    }
                } header: {
                    GroupHeader(group: group)
                }
            }
            if let session = model.session {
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

private struct SidebarRow: View {
    let entry: SidebarEntry
    let mailboxes: MailboxListModel

    var body: some View {
        Label(entry.title, systemImage: symbol)
            .padding(.leading, CGFloat(entry.depth) * 14)
            .badge(entry.count?.value ?? 0)
            .tag(entry.selection)
            .accessibilityIdentifier("sidebar.\(entry.id)")
            .contextMenu {
                // The model has no "mark all as read" yet; the entry stays visible so the menu does not change shape.
                Button("Mark All as Read") {}
                    .disabled(true)
                if isUserFolder {
                    Button("New Subfolder…") {}
                        .disabled(true)
                    Button("Rename…") {}
                        .disabled(true)
                    Button("Delete Folder…") {}
                        .disabled(true)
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityIdentifier("sidebar.group.\(group.id)")
    }

    private var label: String {
        guard group.isShared, let permission = group.permission else { return group.name }
        return "\(group.name), \(permission.title)"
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
                if features.contacts { area("Contacts", "person.2") }
                if features.drive { area("Drive", "externaldrive") }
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
