import SwiftUI
import TMDesign
import TMFeatures
import TMMailContent
import TMModel

/// The third column: the open message (plans/01 M3.3).
struct ReaderColumn: View {
    let model: MailWindowModel
    var focus: FocusState<MailColumn?>.Binding

    var body: some View {
        if let reader = model.reader {
            ReaderContent(model: model, reader: reader, focus: focus)
        } else {
            EmptyStateView(title: "No message selected", systemImage: "envelope.open")
        }
    }
}

private struct ReaderContent: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: MailWindowModel
    let reader: ReaderModel
    var focus: FocusState<MailColumn?>.Binding

    /// A message opens when exactly one row (or one search result) is selected.
    private var openID: String? { model.openEmailID }

    var body: some View {
        content
            .task(id: openID) {
                guard let openID else {
                    reader.close()
                    model.conversation?.close()
                    return
                }
                async let thread: Void = openConversation(of: openID)
                await Performance.interval("MessageSwitch") { await reader.open(emailId: openID) }
                await model.prefetchNext(after: openID)
                await thread
            }
            .inspector(isPresented: $model.isNotesShown) { notes }
            .accessibilityIdentifier("reader")
    }

    private func openConversation(of id: String) async {
        await model.conversation?.open(emailId: id)
    }

    /// The notes of the open conversation (plans/01 M6.4); any message of the conversation addresses them.
    @ViewBuilder
    private var notes: some View {
        Group {
            if let session = model.session, session.features.extras, let openID {
                NotesInspector(session: session, messageID: openID)
                    .id(openID)
            } else {
                EmptyStateView(title: "No message selected", systemImage: "note.text", message: "Select a message to see the notes of its conversation.")
            }
        }
        .inspectorColumnWidth(min: 240, ideal: 300, max: 440)
    }

    @ViewBuilder
    private var content: some View {
        switch reader.state {
        case .idle:
            if model.selectedCount > 1 {
                EmptyStateView(title: "\(model.selectedCount) messages selected", systemImage: "envelope.stack")
            } else {
                EmptyStateView(title: "No message selected", systemImage: "envelope.open")
            }
        case .loading:
            LoadingStateView("Loading message…")
        case .failed(let failure):
            failureView(failure)
        case .loaded:
            if let conversation = model.conversation, conversation.openedID == openID, conversation.isConversation {
                ConversationView(model: model, conversation: conversation, focus: focus)
            } else if let detail = reader.detail, let rendered = reader.rendered {
                MessageView(model: model, reader: reader, detail: detail, rendered: rendered, focus: focus)
            } else {
                LoadingStateView("Loading message…")
            }
        }
    }

    @ViewBuilder
    private func failureView(_ failure: LoadFailure) -> some View {
        switch failure {
        case .forbidden:
            PermissionDeniedView(reason: "Your account is not allowed to read this message.")
        case .offline:
            EmptyStateView(
                title: "You are offline", systemImage: "wifi.slash",
                message: "This message is not saved on this Mac yet. It loads when the connection is back.",
                action: StateAction("Try Again") { reopen() })
        case .unauthorized:
            EmptyStateView(
                title: "Sign in again", systemImage: "key", message: "Tarle Mail no longer accepts this sign-in.",
                action: StateAction("Sign In…") { app.isAddingAccount = true })
        case .notFound, .failed:
            ErrorStateView(message: failure.message) { reopen() }
        }
    }

    private func reopen() {
        guard let openID else { return }
        Task { await reader.open(emailId: openID) }
    }
}

/// One message alone: the whole column is its text, with the quick reply under it.
private struct MessageView: View {
    let model: MailWindowModel
    let reader: ReaderModel
    let detail: EmailDetail
    let rendered: RenderedMail
    var focus: FocusState<MailColumn?>.Binding
    @State private var linkTarget: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                MessageContent(
                    model: model, reader: reader, detail: detail, rendered: rendered, linkTarget: $linkTarget)
                QuickReplyView(reader: reader, detail: detail)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .focusable()
        .focused(focus, equals: .reader)
        .overlay(alignment: .bottomLeading) { LinkStatusLine(target: linkTarget) }
    }
}

/// A message of the reader: header, the notice about blocked images, the text and the attachments.
private struct MessageContent: View {
    let model: MailWindowModel
    let reader: ReaderModel
    let detail: EmailDetail
    let rendered: RenderedMail
    @Binding var linkTarget: String?
    /// Inside a conversation the subject is shown once on top, and a message can be folded away.
    var showsSubject = true
    var onCollapse: (() -> Void)?
    var onActivate: (() -> Void)?
    @Environment(\.openWindow) private var openWindow
    @State private var webHeight: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MessageHeader(model: model, reader: reader, detail: detail, showsSubject: showsSubject, onCollapse: onCollapse)
                .simultaneousGesture(TapGesture().onEnded { onActivate?() })
            if reader.remoteDecision == .blocked {
                RemoteContentBanner(reader: reader)
            }
            MailWebView(
                html: ReaderHTML.prepare(rendered), reader: reader,
                height: $webHeight, linkTarget: $linkTarget,
                onCompose: { openWindow(value: ComposeRequest.mailto($0, accountID: reader.session.id.rawValue)) }
            )
            .id(reader.session.id)
            .frame(height: webHeight)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel("Message text")
            attachments
        }
    }

    @ViewBuilder
    private var attachments: some View {
        let files = detail.attachments.filter { !$0.isInline }
        if !files.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Attachments")
                    .font(TMTypography.sectionTitle)
                ForEach(files, id: \.blobId) { attachment in
                    AttachmentCard(
                        attachment: attachment, messageID: detail.id, model: model, loader: AttachmentLoader(session: reader.session))
                }
            }
        }
    }
}

/// The real target of the link under the pointer or just opened, like the status bar of a browser.
private struct LinkStatusLine: View {
    let target: String?

    var body: some View {
        if let text = target {
            Text(verbatim: text)
                .font(.footnote)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(TMColor.separator))
                .padding(8)
                .allowsHitTesting(false)
                .accessibilityIdentifier("reader.linkTarget")
        }
    }
}

/// All messages of the thread, oldest first: the opened one and the newest are expanded, the others are a line each
/// (plans/01 M3.3). Reply, View Original and the like apply to the message last touched.
private struct ConversationView: View {
    let model: MailWindowModel
    let conversation: ConversationReaderModel
    var focus: FocusState<MailColumn?>.Binding
    @State private var linkTarget: String?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    ForEach(conversation.messages) { message in
                        row(message)
                            .id(message.id)
                    }
                    quickReply
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .task(id: conversation.openedID) {
                // The web views report their heights a moment after they load; the opened message then stays on top.
                try? await Task.sleep(for: .milliseconds(250))
                if let id = conversation.openedID { proxy.scrollTo(id, anchor: .top) }
            }
        }
        .focusable()
        .focused(focus, equals: .reader)
        .overlay(alignment: .bottomLeading) { LinkStatusLine(target: linkTarget) }
        .accessibilityIdentifier("reader.conversation")
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: subject)
                .font(TMTypography.screenTitle)
                .textSelection(.enabled)
                .accessibilityIdentifier("reader.subject")
            Spacer(minLength: 8)
            Text("\(conversation.messages.count) messages")
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
                .accessibilityIdentifier("reader.conversationCount")
            Button(conversation.isFullyExpanded ? "Collapse All" : "Expand All") {
                if conversation.isFullyExpanded {
                    conversation.collapseAll()
                } else {
                    Task { await conversation.expandAll() }
                }
            }
            .controlSize(.small)
            .accessibilityIdentifier("reader.expandAll")
        }
    }

    private var subject: String {
        let text = conversation.messages.last?.subject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? String(localized: "(No subject)") : text
    }

    @ViewBuilder
    private func row(_ message: EmailSummary) -> some View {
        if conversation.isExpanded(message.id) {
            ExpandedMessage(model: model, conversation: conversation, message: message, linkTarget: $linkTarget)
        } else {
            CollapsedMessageRow(message: message) { Task { await conversation.toggle(message.id) } }
        }
    }

    /// The quick reply answers the active message, once that is loaded.
    @ViewBuilder
    private var quickReply: some View {
        if let id = conversation.activeMessageID {
            let reader = conversation.reader(for: id)
            if let detail = reader.detail, detail.id == id {
                QuickReplyView(reader: reader, detail: detail)
            }
        }
    }
}

/// An expanded message of a conversation: its own reader decides between loading, failure and the text.
private struct ExpandedMessage: View {
    let model: MailWindowModel
    let conversation: ConversationReaderModel
    let message: EmailSummary
    @Binding var linkTarget: String?

    var body: some View {
        let reader = conversation.reader(for: message.id)
        content(reader)
            .padding(.leading, 10)
            .overlay(alignment: .leading) {
                if conversation.activeMessageID == message.id {
                    Capsule().fill(TMColor.accent).frame(width: 3)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("conversation.expanded.\(message.id)")
    }

    @ViewBuilder
    private func content(_ reader: ReaderModel) -> some View {
        switch reader.state {
        case .loaded:
            if let detail = reader.detail, let rendered = reader.rendered {
                MessageContent(
                    model: model, reader: reader, detail: detail, rendered: rendered, linkTarget: $linkTarget,
                    showsSubject: false, onCollapse: { Task { await conversation.toggle(message.id) } },
                    onActivate: { conversation.activate(message.id) })
            } else {
                loading
            }
        case .idle, .loading:
            loading
        case .failed(let failure):
            HStack {
                Text(verbatim: failure.message)
                    .foregroundStyle(TMColor.danger)
                Spacer()
                Button("Try Again") { Task { await reader.open(emailId: message.id) } }
            }
            .font(TMTypography.secondary)
        }
    }

    private var loading: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Loading message…")
                .foregroundStyle(TMColor.secondaryLabel)
        }
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
    }
}

/// A folded message: one line with the sender, the start of the text and the date.
private struct CollapsedMessageRow: View {
    let message: EmailSummary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                AvatarView(name: sender?.name, email: sender?.email ?? "", size: 24)
                Text(verbatim: senderTitle)
                    .font(TMTypography.sender.weight(message.isUnread ? .semibold : .regular))
                    .lineLimit(1)
                Text(verbatim: message.preview)
                    .font(TMTypography.preview)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(message.receivedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(TMTypography.timestamp)
                    .foregroundStyle(TMColor.secondaryLabel)
                Image(systemName: "chevron.down")
                    .imageScale(.small)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(TMColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(senderTitle), \(message.preview)"))
        .accessibilityHint("Shows the message")
        .accessibilityIdentifier("conversation.message.\(message.id)")
    }

    private var sender: EmailAddress? { message.from.first }

    private var senderTitle: String {
        guard let sender else { return String(localized: "Unknown sender") }
        let name = sender.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? sender.email : name
    }
}

private struct MessageHeader: View {
    let model: MailWindowModel
    let reader: ReaderModel
    let detail: EmailDetail
    var showsSubject = true
    var onCollapse: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsSubject {
                Text(verbatim: subject)
                    .font(TMTypography.screenTitle)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("reader.subject")
            }
            HStack(alignment: .top, spacing: 10) {
                AvatarView(name: sender?.name, email: sender?.email ?? "", size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: senderText)
                        .font(TMTypography.sender)
                        .textSelection(.enabled)
                    recipients("To", detail.summary.to)
                    recipients("Cc", detail.cc)
                }
                Spacer(minLength: 8)
                Text(detail.summary.receivedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(TMTypography.timestamp)
                    .foregroundStyle(TMColor.secondaryLabel)
                if let onCollapse {
                    Button("Collapse", systemImage: "chevron.up", action: onCollapse)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Collapse")
                        .accessibilityIdentifier("conversation.collapse.\(detail.id)")
                }
            }
            if reader.session.features.extras {
                MessageExtrasBar(
                    model: model, session: reader.session, messageID: detail.summary.id, sender: sender, isSent: isSent)
                    .id(detail.summary.id)
            }
            Divider()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.header")
    }

    private var sender: EmailAddress? { detail.summary.from.first }

    /// The message sits in a Sent folder: it is the user's own, so the header shows its opens.
    private var isSent: Bool {
        detail.summary.mailboxIds.contains { id in
            if case .role(_, .sent)? = MailboxRef(encoded: id) { true } else { false }
        }
    }

    private var subject: String {
        let text = detail.summary.subject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? String(localized: "(No subject)") : text
    }

    private var senderText: String {
        guard let sender else { return String(localized: "Unknown sender") }
        return Self.format(sender)
    }

    @ViewBuilder
    private func recipients(_ label: LocalizedStringKey, _ addresses: [EmailAddress]) -> some View {
        if !addresses.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(label).foregroundStyle(TMColor.secondaryLabel)
                Text(verbatim: addresses.map(Self.format).joined(separator: ", "))
                    .textSelection(.enabled)
            }
            .font(TMTypography.secondary)
        }
    }

    private static func format(_ address: EmailAddress) -> String {
        let name = address.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? address.email : "\(name) <\(address.email)>"
    }
}

/// "External content blocked": load once, or always for this sender. Loading goes through the server's image proxy.
private struct RemoteContentBanner: View {
    let reader: ReaderModel

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "photo.badge.exclamationmark")
                .font(.title3)
                .foregroundStyle(TMColor.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Remote content blocked")
                    .fontWeight(.semibold)
                Text("Images are not loaded from the sender's server. If you load them, your Tarle Mail server fetches them, so the sender does not see your Mac.")
                    .foregroundStyle(TMColor.secondaryLabel)
                if let failure = reader.settingsFailure {
                    Text(verbatim: failure == .forbidden
                        ? String(localized: "This sign-in cannot save settings, so “Always” is not available.")
                        : failure.message)
                        .foregroundStyle(TMColor.danger)
                }
            }
            .font(TMTypography.banner)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                Button("Load Once") { Task { await reader.allowRemoteContentOnce() } }
                    .accessibilityIdentifier("reader.remoteOnce")
                Button("Always for Sender") { Task { await reader.alwaysAllowRemoteContentFromSender() } }
                    .disabled(!reader.session.features.settings)
                    .help(reader.session.features.settings ? "" : String(localized: "This sign-in cannot save settings."))
                    .accessibilityIdentifier("reader.remoteAlways")
            }
            .controlSize(.small)
        }
        .padding(12)
        .background(TMColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.remoteBanner")
    }
}
