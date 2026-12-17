import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// The assistant as a sheet (plans/06 I10): opened from the message list and the reader. It knows the open message,
/// so "this mail" means what the user reads. Links in answers open the app's own screens.
struct AssistantSheet: View {
    let session: AccountSession
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var chat: AgentChatModel
    @State private var dictation: DictationModel
    @State private var showsHistory = false
    /// A question asked through Siri: sent once the chat is ready.
    private let question: String?
    @AppStorage("assistant.privacyNoticeAccepted") private var acceptedNotice = false

    init(session: AccountSession, currentMessageID: String?, question: String? = nil) {
        self.session = session
        self.question = question
        let mailboxes = session.profile?.mailboxes ?? []
        let mailbox = mailboxes.first(where: \.isPrimary) ?? mailboxes.first
        _chat = State(initialValue: AgentChatModel(api: session.services.api.agent, mailboxID: mailbox?.id ?? "", currentMessageID: currentMessageID))
        _dictation = State(initialValue: DictationModel(api: session.services.api.agent))
    }

    var body: some View {
        NavigationStack {
            AssistantChatView(
                chat: chat, dictation: dictation, mailboxes: session.profile?.mailboxes ?? [], api: session.services.api.agent,
                server: session.services.api.baseURL, initialQuestion: question, open: open
            )
            .navigationTitle("Assistant")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark", role: .cancel) {
                        dictation.cancel()
                        dismiss()
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("assistant-close")
                }
                if acceptedNotice, chat.availability == .available {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button {
                            showsHistory = true
                        } label: {
                            Label("Conversations", systemImage: "clock.arrow.circlepath")
                        }
                        .accessibilityIdentifier("assistant-history")
                        Button {
                            chat.startNewConversation()
                        } label: {
                            Label("New Conversation", systemImage: "square.and.pencil")
                        }
                        .disabled(chat.items.isEmpty)
                        .accessibilityIdentifier("assistant-new")
                    }
                }
            }
            .sheet(isPresented: $showsHistory) {
                AssistantHistoryList(chat: chat)
            }
        }
        .onDisappear { dictation.cancel() }
    }

    private func open(_ link: AgentLink) {
        switch link {
        case .message(let id):
            show(id, in: router.selection ?? .allInboxes)
        case .draft(let id):
            show(id, in: .drafts)
        case .review:
            // Handled by the chat view itself.
            break
        case .web:
            if let url = link.webURL(server: session.services.api.baseURL) { openURL(url) }
        }
    }

    private func show(_ id: String, in selection: MailSelection) {
        dictation.cancel()
        dismiss()
        router.tab = .mail
        router.selection = selection
        router.emailID = id
    }
}

/// The stored conversations of the mailbox: open one to continue it, swipe to delete.
struct AssistantHistoryList: View {
    let chat: AgentChatModel
    @Environment(\.dismiss) private var dismiss
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            Group {
                if !loaded {
                    LoadingStateView()
                } else if chat.conversations.isEmpty {
                    EmptyStateView(title: "No Conversations", systemImage: "bubble.left.and.bubble.right")
                } else {
                    List {
                        ForEach(chat.conversations) { conversation in
                            Button {
                                Task {
                                    await chat.open(conversation)
                                    dismiss()
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: conversation.title.isEmpty ? String(localized: "New Conversation") : conversation.title)
                                        .lineLimit(2)
                                    Text(conversation.updatedAt, format: .relative(presentation: .named))
                                        .font(TMTypography.timestamp)
                                        .foregroundStyle(TMColor.secondaryLabel)
                                }
                            }
                            .tint(.primary)
                        }
                        .onDelete { offsets in
                            let doomed = offsets.map { chat.conversations[$0] }
                            Task { for conversation in doomed { await chat.delete(conversation) } }
                        }
                    }
                }
            }
            .navigationTitle("Conversations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task {
            await chat.loadConversations()
            loaded = true
        }
    }
}

/// The sparkles button that opens the assistant, for toolbars.
struct AssistantButton: View {
    @Environment(AppRouter.self) private var router

    var body: some View {
        Button {
            router.isAssistantPresented = true
        } label: {
            Label("Assistant", systemImage: "sparkles")
        }
        .accessibilityIdentifier("open-assistant")
    }
}
