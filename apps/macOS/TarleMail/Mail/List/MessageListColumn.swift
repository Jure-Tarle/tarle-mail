import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// The second column: the messages of the selected folder (plans/01 M3.2).
struct MessageListColumn: View {
    let model: MailWindowModel
    var focus: FocusState<MailColumn?>.Binding

    var body: some View {
        if model.isSearching, let search = model.search {
            SearchResultsView(model: model, search: search)
        } else if let list = model.list {
            MessageListContent(model: model, list: list, focus: focus)
        } else {
            EmptyStateView(title: "No folder selected", systemImage: "sidebar.left")
        }
    }
}

private struct MessageListContent: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    let model: MailWindowModel
    @Bindable var list: MessageListModel
    var focus: FocusState<MailColumn?>.Binding
    @AppStorage(LocalPreference.previewLinesKey) private var previewLines = 2
    @AppStorage(WebShortcuts.defaultsKey) private var webShortcuts = false
    @State private var awaitingSecondKey = false

    var body: some View {
        VStack(spacing: 0) {
            if list.isOffline, list.state == .loaded {
                OfflineBanner(detail: "Showing messages saved on this Mac.")
            }
            content
        }
        .overlay(alignment: .bottom) { ActionErrorBanner(list: list) }
        .task(id: followUpsKey) { await model.loadFollowUps() }
        .accessibilityIdentifier("messageList")
    }

    /// The due reminders sit on top of All Inboxes, for accounts with the extras.
    private var showsFollowUps: Bool {
        list.selection == .allInboxes && model.session?.features.extras == true
    }

    /// Reloads the reminders when the list shows them for the first time and whenever it syncs.
    private var followUpsKey: String {
        "\(showsFollowUps)-\(model.session?.syncStatus == .syncing)"
    }

    @ViewBuilder
    private var content: some View {
        switch list.state {
        case .loading:
            LoadingStateView("Loading messages…")
        case .empty:
            EmptyStateView(title: "No messages", systemImage: "tray", message: "New mail shows up here.")
        case .failed(let failure):
            failureView(failure)
        case .loaded:
            rows
        }
    }

    @ViewBuilder
    private func failureView(_ failure: LoadFailure) -> some View {
        switch failure {
        case .forbidden:
            PermissionDeniedView(reason: "Your account is not allowed to see this folder.")
        case .offline:
            EmptyStateView(
                title: "You are offline", systemImage: "wifi.slash",
                message: "This folder is not saved on this Mac yet. It loads when the connection is back.",
                action: StateAction("Try Again") { Task { await list.reload() } })
        case .unauthorized:
            EmptyStateView(
                title: "Sign in again", systemImage: "key", message: "Tarle Mail no longer accepts this sign-in.",
                action: StateAction("Sign In…") { app.isAddingAccount = true })
        case .notFound, .failed:
            ErrorStateView(message: failure.message) { Task { await list.reload() } }
        }
    }

    private var rows: some View {
        List(selection: $list.selectedIDs) {
            if showsFollowUps, let followUps = model.followUps {
                DueFollowUpsSection(model: model, followUps: followUps)
            }
            ForEach(list.rows) { row in
                MessageRowView(
                    email: row.email, showsRecipient: showsRecipient, previewLines: previewLines, threadCount: row.threadCount)
                    .draggable(DraggedMessages(ids: list.selectedIDs.contains(row.id) ? list.selectedIDs : [row.id]))
                    .onAppear {
                        if row.id == list.rows.last?.id { Task { await list.loadOlder() } }
                    }
            }
            footer
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: String.self) { ids in
            let ids = ids.isEmpty ? nil : ids
            MessageActionMenu(model: model, ids: ids)
        } primaryAction: { ids in
            // Double-click and Return open the message in a window of its own.
            guard ids.count == 1, ids == list.selectedIDs else { return }
            model.run(.openInWindow, in: context)
        }
        .focused(focus, equals: .list)
        .onKeyPress(phases: .down) { press in handle(press) }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y > 24
        } action: { _, awayFromTop in
            list.holdsNewMail = awayFromTop
        }
        .overlay(alignment: .top) { newMailPill }
    }

    /// The single keys of the web app, when Settings › Keyboard turns them on. Only plain keys; Command, Option and
    /// Control stay with the menus.
    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard webShortcuts, press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
        let outcome = WebShortcuts.resolve(press.characters, pending: awaitingSecondKey)
        awaitingSecondKey = outcome.pending
        guard let command = outcome.command else { return outcome.pending ? .handled : .ignored }
        model.run(command, in: context)
        return .handled
    }

    private var context: CommandContext {
        CommandContext(
            openCompose: { openWindow(value: $0) }, openSettings: { openSettings() },
            openMessage: { openWindow(value: $0) }, chooseFolder: { AttachmentFolderPicker.choose() })
    }

    @ViewBuilder
    private var footer: some View {
        if list.isLoadingOlder {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .selectionDisabled()
        } else if let failure = list.olderFailure {
            HStack {
                Text(verbatim: failure.message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Try Again") { Task { await list.loadOlder() } }
            }
            .selectionDisabled()
        }
    }

    @ViewBuilder
    private var newMailPill: some View {
        if list.newMailCount > 0 {
            Button {
                Task { await list.showNewMail() }
            } label: {
                Label("\(list.newMailCount) new messages", systemImage: "arrow.up")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(TMColor.separator))
            .padding(.top, 8)
            .transition(.opacity)
            .accessibilityIdentifier("messageList.newMail")
        }
    }

    /// Sent mail lists its recipient, not the sender (plans/01 M3.2).
    private var showsRecipient: Bool {
        switch list.selection {
        case .sent: true
        case .mailbox(let id):
            if case .role(_, .sent)? = MailboxRef(encoded: id) { true } else { false }
        default: false
        }
    }
}

/// A change the server refused was rolled back: say so (plans/01 M4.1).
private struct ActionErrorBanner: View {
    let list: MessageListModel

    var body: some View {
        if let error = list.lastError {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(TMColor.warning)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(error.isForbidden ? "The change was not allowed and was undone." : "The change failed and was undone.")
                        .fontWeight(.semibold)
                    Text(verbatim: error.message)
                        .foregroundStyle(TMColor.secondaryLabel)
                }
                .font(.callout)
                Spacer(minLength: 8)
                Button("Dismiss") { list.dismissError() }
                    .controlSize(.small)
            }
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(TMColor.separator))
            .padding(8)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("messageList.actionError")
        }
    }
}
