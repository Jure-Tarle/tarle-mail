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
    @State private var model: MessageListModel
    @State private var folderName: String?

    init(session: AccountSession, selection: MailSelection, style: MailRowStyle) {
        self.session = session
        self.selection = selection
        self.style = style
        _model = State(initialValue: MessageListModel(session: session, selection: selection))
    }

    var body: some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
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
            .animation(.snappy, value: model.newMailCount)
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
                await model.start()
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
            EmptyStateView(title: "No messages", systemImage: "tray", message: "New mail shows up here.")
        case .failed(let failure):
            LoadFailureView(failure: failure) { Task { await model.reload() } }
        case .loaded:
            list
        }
    }

    private var list: some View {
        @Bindable var router = router
        return List(selection: style == .select ? $router.emailID : nil) {
            ForEach(model.rows) { row in
                rowView(row)
                    .modifier(MessageRowActions(model: model, row: row))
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
        .listStyle(.plain)
        .refreshable {
            await session.refresh()
            await model.reload()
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
        let content = MessageRowView(email: row.email, showsRecipient: selection == .sent || selection == .drafts)
        switch style {
        case .push:
            NavigationLink(value: MailRoute.message(row.id)) { content }
                .accessibilityIdentifier("message-\(row.id)")
        case .select:
            content
                .tag(row.id)
                .accessibilityIdentifier("message-\(row.id)")
        }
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
        .transition(.move(edge: .top).combined(with: .opacity))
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
