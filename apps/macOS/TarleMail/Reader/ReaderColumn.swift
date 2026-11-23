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
                if let openID {
                    await Performance.interval("MessageSwitch") { await reader.open(emailId: openID) }
                } else {
                    reader.close()
                }
            }
            .inspector(isPresented: $model.isNotesShown) { notes }
            .accessibilityIdentifier("reader")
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
            if let detail = reader.detail, let rendered = reader.rendered {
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

private struct MessageView: View {
    let model: MailWindowModel
    let reader: ReaderModel
    let detail: EmailDetail
    let rendered: RenderedMail
    var focus: FocusState<MailColumn?>.Binding
    @Environment(\.openWindow) private var openWindow
    @State private var webHeight: CGFloat = 40
    @State private var linkTarget: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                MessageHeader(model: model, reader: reader, detail: detail)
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
                QuickReplyView(reader: reader, detail: detail)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .focusable()
        .focused(focus, equals: .reader)
        .overlay(alignment: .bottomLeading) { statusLine }
    }

    @ViewBuilder
    private var attachments: some View {
        let files = detail.attachments.filter { !$0.isInline }
        if !files.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Attachments")
                    .font(TMTypography.sectionTitle)
                ForEach(files, id: \.blobId) { attachment in
                    AttachmentCard(attachment: attachment, loader: AttachmentLoader(session: reader.session))
                }
            }
        }
    }

    /// The real target of the link under the pointer or just opened, like the status bar of a browser.
    @ViewBuilder
    private var statusLine: some View {
        if let text = linkTarget {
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

private struct MessageHeader: View {
    let model: MailWindowModel
    let reader: ReaderModel
    let detail: EmailDetail

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: subject)
                .font(TMTypography.screenTitle)
                .textSelection(.enabled)
                .accessibilityIdentifier("reader.subject")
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
