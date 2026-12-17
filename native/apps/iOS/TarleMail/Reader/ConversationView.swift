import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// A conversation: the subject, then its messages, newest and opened ones expanded. The bottom bar carries the
/// actions on the conversation; the arrows go to the neighbours in the list the message came from.
struct ConversationView: View {
    let session: AccountSession
    let emailID: String
    @Environment(AppRouter.self) private var router
    @Environment(ComposeCoordinator.self) private var composer
    @Environment(ToastCenter.self) private var toasts
    @Environment(LocalPreferences.self) private var preferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var isSnoozing = false
    @State private var isFollowingUp = false
    @State private var model: ConversationModel
    @State private var canArchive = false
    @State private var canDelete = false
    @State private var confirmsDelete = false
    @State private var showsOriginal = false

    init(session: AccountSession, emailID: String) {
        self.session = session
        self.emailID = emailID
        _model = State(initialValue: ConversationModel(session: session, emailID: emailID))
    }

    var body: some View {
        content
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            // On the iPhone the bar of the conversation takes the place of the tab bar, as in Mail. The iPad keeps its tab
            // bar (at the top of the screen) next to the open message.
            .toolbarVisibility(sizeClass == .compact ? .hidden : .automatic, for: .tabBar)
            .alert(
                "Action failed",
                isPresented: Binding(get: { model.actionFailure != nil }, set: { if !$0 { model.dismissActionFailure() } })
            ) {
                Button("OK") { model.dismissActionFailure() }
            } message: {
                Text(verbatim: model.actionFailure?.userMessage ?? "")
            }
            .confirmationDialog("Delete this conversation?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { run(.delete) }
            }
            .navigationDestination(isPresented: $showsOriginal) {
                OriginalMessageView(session: session, emailID: model.opened?.id ?? emailID)
            }
            .sheet(isPresented: $isSnoozing) {
                SnoozeSheet { date in
                    guard let id = model.opened?.id else { return }
                    Task {
                        await SnoozeRunner.snooze([id], until: date, session: session, toasts: toasts)
                        router.emailID = nil
                    }
                }
            }
            .sheet(isPresented: $isFollowingUp) {
                FollowUpSheet { choice in
                    Task { await choice.arm(messageID: model.opened?.id ?? emailID, session: session, toasts: toasts) }
                }
            }
            .task {
                model.expandsAll = preferences.expandsAllMessages
                await model.load()
                await refreshAvailability()
                for await _ in session.changes() {
                    await model.reload()
                    await refreshAvailability()
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            LoadingStateView("Loading message…")
        case .failed(let failure):
            LoadFailureView(failure: failure) { Task { await model.reload() } }
        case .loaded:
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: model.subject)
                        .font(TMTypography.screenTitle)
                        .padding()
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("reader-subject")
                    Divider()
                    ForEach(model.messages) { message in
                        MessageCardView(
                            session: session, email: message, isExpanded: model.expanded.contains(message.id)
                        ) {
                            withAnimation(reduceMotion ? nil : .snappy) {
                                if model.expanded.contains(message.id) {
                                    model.expanded.remove(message.id)
                                } else {
                                    model.expanded.insert(message.id)
                                }
                            }
                        }
                    }
                    if session.features.extras {
                        NotesSection(session: session, messageID: emailID)
                    }
                }
            }
            .accessibilityIdentifier("conversation")
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if session.features.agent {
            ToolbarItem(placement: .topBarTrailing) {
                AssistantButton()
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                go(by: -1)
            } label: {
                Label("Previous", systemImage: "chevron.up")
            }
            .disabled(neighbour(by: -1) == nil)
            Button {
                go(by: 1)
            } label: {
                Label("Next", systemImage: "chevron.down")
            }
            .disabled(neighbour(by: 1) == nil)
        }
        ToolbarItemGroup(placement: .bottomBar) {
            Button {
                run(.archive)
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
            .disabled(!canArchive)
            .accessibilityIdentifier("reader-archive")
            Spacer()
            Button {
                if model.messages.contains(where: { isInTrashOrDrafts($0) }) { confirmsDelete = true } else { run(.delete) }
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .disabled(!canDelete)
            .accessibilityIdentifier("reader-delete")
            Spacer()
            Button {
                compose(.reply)
            } label: {
                Label("Reply", systemImage: "arrowshape.turn.up.left")
            }
            .disabled(model.opened == nil)
            .accessibilityIdentifier("reader-reply")
            Spacer()
            Menu {
                if session.features.agent {
                    Button {
                        compose(.replyWithAI)
                    } label: {
                        Label("Reply with AI", systemImage: "sparkles")
                    }
                    .accessibilityIdentifier("reader-reply-ai")
                    Divider()
                }
                Button {
                    compose(.replyAll)
                } label: {
                    Label("Reply All", systemImage: "arrowshape.turn.up.left.2")
                }
                .accessibilityIdentifier("reader-reply-all")
                Button {
                    compose(.forward)
                } label: {
                    Label("Forward", systemImage: "arrowshape.turn.up.right")
                }
                .accessibilityIdentifier("reader-forward")
                Divider()
                Button {
                    run(.toggleRead)
                } label: {
                    Label(
                        model.opened?.isUnread == false ? "Mark as Unread" : "Mark as Read",
                        systemImage: "envelope.badge")
                }
                Button {
                    run(.toggleFlag)
                } label: {
                    Label(
                        model.opened?.isFlagged == true ? "Remove Flag" : "Flag", systemImage: "flag")
                }
                Button {
                    run(.markSpam)
                } label: {
                    Label("Move to Spam", systemImage: "xmark.bin")
                }
                Button {
                    showsOriginal = true
                } label: {
                    Label("View Original", systemImage: "doc.plaintext")
                }
                .accessibilityIdentifier("reader-view-original")
                if session.features.extras {
                    Divider()
                    Button {
                        isSnoozing = true
                    } label: {
                        Label("Snooze…", systemImage: "moon.zzz")
                    }
                    .accessibilityIdentifier("reader-snooze")
                    Button {
                        isFollowingUp = true
                    } label: {
                        Label("Remind If No Reply…", systemImage: "bell")
                    }
                    .accessibilityIdentifier("reader-follow-up")
                }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .accessibilityIdentifier("reader-more")
        }
    }

    private enum Compose { case reply, replyAll, forward, replyWithAI }

    /// Opens the composer for the message the user opened (the newest one when it is not in the list).
    private func compose(_ kind: Compose) {
        guard let id = model.opened?.id else { return }
        switch kind {
        case .reply: composer.open(.reply(id), in: session)
        case .replyAll: composer.open(.replyAll(id), in: session)
        case .forward: composer.open(.forward(id), in: session)
        case .replyWithAI: composer.open(.reply(id), in: session, writesWithAI: true)
        }
    }

    private func isInTrashOrDrafts(_ email: EmailSummary) -> Bool {
        email.mailboxIds.contains { id in
            if case .role(_, let role)? = MailboxRef(encoded: id) { return role == .trash || role == .drafts }
            return false
        }
    }

    private func refreshAvailability() async {
        canArchive = await model.availability(of: .archive)
        canDelete = await model.availability(of: .delete)
    }

    private func run(_ action: ConversationModel.Action) {
        Task {
            if await model.perform(action) { router.emailID = nil }
        }
    }

    private func neighbour(by offset: Int) -> String? {
        guard let index = router.siblingIDs.firstIndex(of: emailID) else { return nil }
        let target = index + offset
        return router.siblingIDs.indices.contains(target) ? router.siblingIDs[target] : nil
    }

    private func go(by offset: Int) {
        if let id = neighbour(by: offset) { router.emailID = id }
    }
}
