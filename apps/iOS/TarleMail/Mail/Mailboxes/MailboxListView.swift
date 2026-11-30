import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// Favorites first, then one section per mailbox with its folders. Shared mailboxes carry the user's right as a badge.
/// Each mailbox can be collapsed, and the mailboxes sorted by address or in an order the user arranges.
struct MailboxListView: View {
    let model: MailboxListModel
    let style: MailRowStyle
    @Environment(AppRouter.self) private var router
    @State private var isManagingFolders = false
    @State private var isArranging = false
    @State private var layout: MailboxListLayout

    init(model: MailboxListModel, style: MailRowStyle) {
        self.model = model
        self.style = style
        _layout = State(initialValue: MailboxListLayout(account: model.session.id))
    }

    var body: some View {
        @Bindable var router = router
        Group {
            switch model.state {
            case .loading where model.groups.isEmpty:
                LoadingStateView("Loading mailboxes…")
            case .failed(let failure) where model.groups.isEmpty:
                LoadFailureView(failure: failure) { Task { await model.refresh() } }
            case .empty:
                EmptyStateView(title: "No mailboxes", systemImage: "tray", message: "This account has no mailbox yet.")
            default:
                list
            }
        }
        .floatingComposeButton(session: model.session, isShown: style == .push) {
            if showsList { SyncStatusLine(session: model.session) }
        }
        .navigationTitle("Mailboxes")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    router.isSettingsPresented = true
                } label: {
                    Label("Account", systemImage: "person.crop.circle")
                }
                .accessibilityIdentifier("account-button")
            }
            if showsList, model.groups.count > 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    layoutMenu
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { isManagingFolders = true }
                    .accessibilityIdentifier("edit-folders")
            }
        }
        .sheet(isPresented: $isManagingFolders) {
            FolderManagementView(model: model)
        }
        .sheet(isPresented: $isArranging) {
            ArrangeMailboxesSheet(groups: layout.ordered(model.groups)) { layout.arrange($0) }
        }
        .task {
            await model.start()
        }
    }

    /// Whether the list itself is shown, and not the loading, failure or empty state.
    private var showsList: Bool {
        switch model.state {
        case .loading where model.groups.isEmpty, .failed where model.groups.isEmpty, .empty: false
        default: true
        }
    }

    @ViewBuilder
    private var list: some View {
        @Bindable var router = router
        List(selection: style == .select ? $router.selection : nil) {
            Section("Favorites") {
                ForEach(model.favorites) { entry in
                    row(entry)
                }
            }
            ForEach(layout.ordered(model.groups)) { group in
                Section {
                    if !layout.isCollapsed(group) {
                        ForEach(group.roleFolders) { entry in row(entry) }
                        ForEach(group.customFolders) { entry in row(entry) }
                    }
                } header: {
                    groupHeader(group)
                }
            }
        }
        .refreshable { await model.refresh() }
        .safeAreaInset(edge: .top, spacing: 0) {
            OutboxBanner(session: model.session)
        }
    }

    /// Collapse or expand all mailboxes, and how they are sorted.
    private var layoutMenu: some View {
        Menu {
            let groups = model.groups
            Button {
                layout.toggleAll(groups)
            } label: {
                if layout.allCollapsed(groups) {
                    Label("Expand All", systemImage: "chevron.down")
                } else {
                    Label("Collapse All", systemImage: "chevron.up")
                }
            }
            .accessibilityIdentifier("mailboxes-collapse-all")
            Picker("Sort By", selection: $layout.sort) {
                Text("Default").tag(MailboxGroupSort.automatic)
                Text("Alphabetical").tag(MailboxGroupSort.alphabetical)
                Text("Custom").tag(MailboxGroupSort.custom)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("mailboxes-sort")
            Button {
                isArranging = true
            } label: {
                Label("Arrange Mailboxes…", systemImage: "arrow.up.arrow.down")
            }
            .accessibilityIdentifier("mailboxes-arrange")
        } label: {
            Label("Mailbox Order", systemImage: "arrow.up.arrow.down.circle")
        }
        .accessibilityIdentifier("mailboxes-layout")
    }

    /// The full address (several mailboxes share the part before the `@`), the display name under it, and a chevron
    /// that collapses the mailbox. Collapsed, the header shows the unread count of its inbox.
    private func groupHeader(_ group: MailboxGroup) -> some View {
        let collapsed = layout.isCollapsed(group)
        return Button {
            withAnimation { layout.toggle(group) }
        } label: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(verbatim: group.name)
                            .textCase(nil)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if group.isShared {
                            Image(systemName: "person.2")
                                .accessibilityLabel("Shared mailbox")
                        }
                    }
                    if let displayName = group.displayName {
                        Text(verbatim: displayName)
                            .textCase(nil)
                            .font(TMTypography.secondary)
                            .foregroundStyle(.tmSecondary)
                    }
                }
                Spacer()
                if collapsed, group.unreadCount > 0 {
                    Text(group.unreadCount, format: .number)
                        .font(TMTypography.secondary)
                        .foregroundStyle(.tmSecondary)
                        .accessibilityLabel(Text("\(group.unreadCount) unread"))
                }
                if group.isShared, let permission = group.permission {
                    PermissionBadge(permission: permission)
                        .accessibilityIdentifier("permission-badge-\(group.id)")
                }
                Image(systemName: "chevron.down")
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
                    .foregroundStyle(.tmSecondary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(collapsed ? Text("Collapsed") : Text("Expanded"))
        .accessibilityHint(collapsed ? Text("Shows the folders of this mailbox.") : Text("Hides the folders of this mailbox."))
        .accessibilityIdentifier("mailbox-header-\(group.id)")
    }

    @ViewBuilder
    private func row(_ entry: SidebarEntry) -> some View {
        let content = MailboxRowContent(entry: entry)
        switch style {
        case .push:
            NavigationLink(value: MailRoute.list(entry.selection)) { content }
                .accessibilityIdentifier("mailbox-\(entry.id)")
        case .select:
            content
                .tag(entry.selection)
                .accessibilityIdentifier("mailbox-\(entry.id)")
        }
    }
}

private struct MailboxRowContent: View {
    let entry: SidebarEntry

    var body: some View {
        HStack {
            Label {
                Text(verbatim: entry.title)
            } icon: {
                Image(systemName: Self.symbol(for: entry))
            }
            .titleOnlyAtAccessibilitySize()
            .padding(.leading, CGFloat(entry.depth) * 16)
            Spacer()
            if let count = entry.count, count.value > 0 {
                Text(count.value, format: .number)
                    .font(TMTypography.secondary)
                    .foregroundStyle(.tmSecondary)
                    .accessibilityLabel(label(for: count))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func label(for count: SidebarCount) -> Text {
        switch count {
        case .unread(let value): Text("\(value) unread")
        case .total(let value): Text("\(value) messages")
        }
    }

    private static func symbol(for entry: SidebarEntry) -> String {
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

/// The user's own order of the mailboxes: drag them into place. Saving switches the list to that order.
private struct ArrangeMailboxesSheet: View {
    @State var groups: [MailboxGroup]
    let save: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: group.name)
                        if let displayName = group.displayName {
                            Text(verbatim: displayName)
                                .font(TMTypography.secondary)
                                .foregroundStyle(.tmSecondary)
                        }
                    }
                    .accessibilityIdentifier("arrange-\(group.id)")
                }
                .onMove { groups.move(fromOffsets: $0, toOffset: $1) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Arrange Mailboxes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save(groups.map(\.id))
                        dismiss()
                    }
                    .accessibilityIdentifier("arrange-save")
                }
            }
        }
    }
}
