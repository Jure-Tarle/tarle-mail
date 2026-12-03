import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// The assistant column of the mail window (plans/06 M10, ⇧⌘A). It follows the open message, so "this mail" means
/// what the reader shows; links in answers open the message in this window.
struct MacAssistantPanel: View {
    let model: MailWindowModel
    @Environment(\.openURL) private var openURL
    @State private var showsHistory = false
    @AppStorage("assistant.privacyNoticeAccepted") private var acceptedNotice = false

    var body: some View {
        if let chat = model.assistant, let dictation = model.dictation, let session = model.session {
            VStack(spacing: 0) {
                header(chat)
                Divider()
                AssistantChatView(
                    chat: chat, dictation: dictation, mailboxes: session.profile?.mailboxes ?? [], api: session.services.api.agent,
                    server: session.services.api.baseURL
                ) { link in open(link, server: session.services.api.baseURL) }
            }
            .onChange(of: model.openEmailID, initial: true) { _, id in chat.currentMessageID = id }
            .sheet(isPresented: $showsHistory) {
                MacAssistantHistory(chat: chat)
            }
        } else {
            EmptyStateView(title: "Assistant", systemImage: "sparkles", message: "This sign-in has no access to the assistant.")
        }
    }

    private func header(_ chat: AgentChatModel) -> some View {
        HStack {
            Text("Assistant")
                .font(TMTypography.sectionTitle)
            Spacer()
            Button {
                showsHistory = true
            } label: {
                Label("Conversations", systemImage: "clock.arrow.circlepath")
            }
            .help(Text("Conversations"))
            Button {
                chat.startNewConversation()
            } label: {
                Label("New Conversation", systemImage: "square.and.pencil")
            }
            .help(Text("New Conversation"))
            .disabled(chat.items.isEmpty)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .disabled(!acceptedNotice || chat.availability != .available)
    }

    private func open(_ link: AgentLink, server: URL) {
        switch link {
        case .message(let id), .draft(let id):
            Task { await model.open(emailID: id) }
        case .review:
            break
        case .web:
            if let url = link.webURL(server: server) { openURL(url) }
        }
    }
}

/// The stored conversations of the mailbox, to continue or delete one.
private struct MacAssistantHistory: View {
    let chat: AgentChatModel
    @Environment(\.dismiss) private var dismiss
    @State private var loaded = false
    @State private var selection: AgentConversation.ID?

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if !loaded {
                    LoadingStateView()
                } else if chat.conversations.isEmpty {
                    EmptyStateView(title: "No Conversations", systemImage: "bubble.left.and.bubble.right")
                } else {
                    List(chat.conversations, selection: $selection) { conversation in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: conversation.title.isEmpty ? String(localized: "New Conversation") : conversation.title)
                                .lineLimit(2)
                            Text(conversation.updatedAt, format: .relative(presentation: .named))
                                .font(TMTypography.timestamp)
                                .foregroundStyle(TMColor.secondaryLabel)
                        }
                        .contextMenu {
                            Button("Delete", role: .destructive) { Task { await chat.delete(conversation) } }
                        }
                    }
                }
            }
            Divider()
            HStack {
                Button("Delete", role: .destructive) {
                    if let conversation = selected { Task { await chat.delete(conversation) } }
                }
                .disabled(selected == nil)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Open") {
                    if let conversation = selected {
                        Task {
                            await chat.open(conversation)
                            dismiss()
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected == nil)
            }
            .padding()
        }
        .frame(minWidth: 380, minHeight: 360)
        .task {
            await chat.loadConversations()
            loaded = true
        }
    }

    private var selected: AgentConversation? {
        chat.conversations.first { $0.id == selection }
    }
}
