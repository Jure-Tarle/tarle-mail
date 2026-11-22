import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// Favorites first, then one section per mailbox with its folders. Shared mailboxes carry the user's right as a badge.
struct MailboxListView: View {
    let model: MailboxListModel
    let style: MailRowStyle
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var isManagingFolders = false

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
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { isManagingFolders = true }
                    .accessibilityIdentifier("edit-folders")
            }
            if sizeClass != .compact {
                ToolbarItem(placement: .primaryAction) {
                    ComposeButton(session: model.session)
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if sizeClass == .compact { FloatingComposeButton(session: model.session) }
        }
        .sheet(isPresented: $isManagingFolders) {
            FolderManagementView(model: model)
        }
        .task {
            await model.start()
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
            ForEach(model.groups) { group in
                Section {
                    ForEach(group.roleFolders) { entry in row(entry) }
                    ForEach(group.customFolders) { entry in row(entry) }
                } header: {
                    groupHeader(group)
                }
            }
        }
        .refreshable { await model.refresh() }
        .safeAreaInset(edge: .top, spacing: 0) {
            OutboxBanner(session: model.session)
        }
        .safeAreaInset(edge: .bottom) {
            Text(model.statusText)
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(.bar)
                .accessibilityIdentifier("sync-status")
        }
    }

    private func groupHeader(_ group: MailboxGroup) -> some View {
        HStack {
            Text(verbatim: group.name)
            if group.isShared {
                Image(systemName: "person.2")
                    .accessibilityLabel("Shared mailbox")
            }
            Spacer()
            if group.isShared, let permission = group.permission {
                PermissionBadge(permission: permission)
                    .accessibilityIdentifier("permission-badge-\(group.id)")
            }
        }
        .accessibilityElement(children: .combine)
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
            .padding(.leading, CGFloat(entry.depth) * 16)
            Spacer()
            if let count = entry.count, count.value > 0 {
                Text(count.value, format: .number)
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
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
