import SwiftUI
import TMDesign
import TMFeatures
import TMMailContent
import TMModel

/// One message of a conversation: a collapsed row, or the header, the banner for blocked content, the body in a web
/// view and the attachments.
struct MessageCardView: View {
    let session: AccountSession
    let email: EmailSummary
    let isExpanded: Bool
    let toggle: () -> Void

    @Environment(\.openURL) private var openURL
    @Environment(ComposeCoordinator.self) private var composer
    @Environment(ToastCenter.self) private var toasts
    @Environment(AppRouter.self) private var router
    @Environment(LocalPreferences.self) private var preferences
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reader: ReaderModel
    @State private var webHeight: CGFloat = 24
    @State private var showsDetails = false
    @State private var pendingLink: LinkDecision?
    @State private var preview: PreviewItem?
    @State private var attachmentFailure: String?
    @State private var downloading: Set<String> = []
    @State private var savingToDrive: Set<String> = []

    init(session: AccountSession, email: EmailSummary, isExpanded: Bool, toggle: @escaping () -> Void) {
        self.session = session
        self.email = email
        self.isExpanded = isExpanded
        self.toggle = toggle
        // tel: links are offered, and only after a confirmation (LinkDecision.confirmCall).
        _reader = State(initialValue: ReaderModel(session: session, linkPolicy: LinkPolicy(allowsCalls: true), imageScheme: ReaderModel.imageScheme))
    }

    private var sender: EmailAddress? { email.from.first }
    private var senderName: String {
        let name = sender?.name?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? (sender?.email ?? String(localized: "Unknown sender")) : name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isExpanded {
                expandedContent
            }
            Divider()
        }
        .task(id: isExpanded) {
            if isExpanded {
                reader.markReadPolicy = preferences.markRead.policy
                await reader.open(emailId: email.id)
            } else {
                reader.close()
            }
        }
        .confirmationDialog(
            linkTitle, isPresented: Binding(get: { pendingLink != nil }, set: { if !$0 { pendingLink = nil } }),
            titleVisibility: .visible, presenting: pendingLink
        ) { decision in
            switch decision {
            case .openExternal(let url): Button("Open in Browser") { openURL(url) }
            case .confirmCall(let url): Button("Call") { openURL(url) }
            case .compose(let components):
                Button("Write Message") {
                    if let url = components.url { composer.open(.mailto(url.absoluteString), in: session) }
                }
            case .block: EmptyView()
            }
        } message: { decision in
            switch decision {
            case .openExternal(let url): Text(verbatim: url.absoluteString)
            case .confirmCall(let url): Text(verbatim: url.path(percentEncoded: false))
            case .compose(let components): Text(verbatim: components.to.joined(separator: ", "))
            case .block: EmptyView()
            }
        }
        .fullScreenCover(item: $preview) { item in
            QuickLookPreview(url: item.url) { preview = nil }
                .ignoresSafeArea()
        }
        .alert(
            "Attachment", isPresented: Binding(get: { attachmentFailure != nil }, set: { if !$0 { attachmentFailure = nil } })
        ) {
            Button("OK") { attachmentFailure = nil }
        } message: {
            Text(verbatim: attachmentFailure ?? "")
        }
    }

    private var linkTitle: LocalizedStringKey {
        switch pendingLink {
        case .confirmCall: "Call this number?"
        case .compose: "Write to this address?"
        default: "Open this link?"
        }
    }

    // MARK: Header

    private var header: some View {
        Button(action: toggle) {
            HStack(alignment: .top, spacing: 12) {
                // At accessibility sizes the avatar gives way, so the texts get the whole width and may wrap.
                if !typeSize.isAccessibilitySize {
                    AvatarView(name: sender?.name, email: sender?.email ?? "", size: 40)
                }
                VStack(alignment: .leading, spacing: 2) {
                    let line = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                    line {
                        Text(verbatim: senderName)
                            .font(TMTypography.sender)
                            .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                        if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
                        Text(verbatim: email.receivedAt.rowTimestamp)
                            .font(TMTypography.timestamp)
                            .foregroundStyle(TMColor.secondaryLabel)
                    }
                    if isExpanded {
                        Text(verbatim: recipientsLine)
                            .font(TMTypography.secondary)
                            .foregroundStyle(TMColor.secondaryLabel)
                            .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    } else {
                        Text(verbatim: email.preview)
                            .font(TMTypography.preview)
                            .foregroundStyle(TMColor.secondaryLabel)
                            .lineLimit(2)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(senderName), \(email.receivedAt.rowTimestamp)"))
        .accessibilityHint(isExpanded ? "Collapses the message" : "Opens the message")
        .accessibilityIdentifier("message-card-\(email.id)")
    }

    private var recipientsLine: String {
        let names = email.to.map { $0.name?.isEmpty == false ? ($0.name ?? "") : $0.email }
        guard let first = names.first else { return "" }
        return names.count > 1 ? String(localized: "To \(first) and \(names.count - 1) more") : String(localized: "To \(first)")
    }

    // MARK: Expanded

    @ViewBuilder
    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            details
            if session.features.extras {
                MessageExtrasBar(session: session, messageID: email.id, sender: sender)
            }
            switch reader.state {
            case .idle, .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 80)
            case .failed(let failure):
                VStack(spacing: 8) {
                    Text(verbatim: failure.userMessage)
                        .font(TMTypography.banner)
                        .foregroundStyle(TMColor.secondaryLabel)
                    Button("Try Again") { Task { await reader.open(emailId: email.id) } }
                }
                .frame(maxWidth: .infinity)
                .padding()
            case .loaded:
                loaded
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 12)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(reduceMotion ? nil : .snappy) { showsDetails.toggle() }
            } label: {
                Text(showsDetails ? "Hide Details" : "Details")
                    .font(TMTypography.secondary)
                    .frame(minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            if showsDetails {
                detailLine("From", [sender].compactMap { $0 })
                detailLine("To", email.to)
                detailLine("Cc", reader.detail?.cc ?? [])
                Text(verbatim: email.receivedAt.formatted(date: .complete, time: .shortened))
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
            }
        }
    }

    @ViewBuilder
    private func detailLine(_ label: LocalizedStringKey, _ addresses: [EmailAddress]) -> some View {
        if !addresses.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(label)
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
                Text(verbatim: addresses.map(Self.display).joined(separator: ", "))
                    .font(TMTypography.secondary)
            }
        }
    }

    private static func display(_ address: EmailAddress) -> String {
        let name = address.name?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? address.email : "\(name) <\(address.email)>"
    }

    @ViewBuilder
    private var loaded: some View {
        if reader.remoteDecision == .blocked {
            remoteBanner
        }
        if let rendered = reader.rendered {
            MailWebView(
                rendered: rendered, reader: reader, height: $webHeight
            ) { pendingLink = $0.isBlock ? nil : $0 }
            .frame(height: webHeight)
            .accessibilityIdentifier("reader-body")
        }
        attachments
    }

    private var remoteBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("External content blocked", systemImage: "eye.slash")
                .font(TMTypography.banner.weight(.semibold))
            if let trackers = reader.rendered?.trackingPixelCount, trackers > 0 {
                Text("This message contains \(trackers) tracking pixels.")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
            }
            let choices = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            choices {
                Button("Load Once") { Task { await reader.allowRemoteContentOnce() } }
                    .accessibilityIdentifier("remote-load-once")
                if session.features.settings {
                    Button("Always for This Sender") { Task { await reader.alwaysAllowRemoteContentFromSender() } }
                        .accessibilityIdentifier("remote-load-always")
                }
            }
            .buttonStyle(.bordered)
            if let failure = reader.settingsFailure {
                Text(verbatim: failure.userMessage)
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.danger)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TMColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("remote-content-banner")
    }

    @ViewBuilder
    private var attachments: some View {
        let files = (reader.detail?.attachments ?? []).filter { !$0.isInline }
        if !files.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(files, id: \.blobId) { attachment in
                    attachmentRow(attachment)
                }
            }
        }
    }

    private func attachmentRow(_ attachment: Attachment) -> some View {
        let id = attachment.blobId.encoded
        let canSaveToDrive = AttachmentDriveSave.canSave(attachment, features: session.features)
        return HStack(spacing: 0) {
            Button {
                open(attachment)
            } label: {
                HStack {
                    if downloading.contains(id) || savingToDrive.contains(id) {
                        ProgressView()
                    } else {
                        Image(systemName: "paperclip")
                    }
                    VStack(alignment: .leading) {
                        Text(verbatim: AttachmentLoader.fileName(for: attachment))
                            .font(TMTypography.body)
                        Text(attachment.size.formatted(.byteCount(style: .file)))
                            .font(TMTypography.secondary)
                            .foregroundStyle(TMColor.secondaryLabel)
                    }
                    Spacer()
                }
                .padding(12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens a preview")
            .accessibilityIdentifier("attachment-\(id)")
            if canSaveToDrive {
                Menu {
                    saveToDriveButton(attachment)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .disabled(savingToDrive.contains(id))
                .accessibilityLabel("Attachment Actions")
                .accessibilityIdentifier("attachment-menu-\(id)")
            }
        }
        .background(TMColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 12))
        .contextMenu {
            if canSaveToDrive { saveToDriveButton(attachment) }
        }
    }

    private func saveToDriveButton(_ attachment: Attachment) -> some View {
        Button {
            saveToDrive(attachment)
        } label: {
            Label("Save to Drive", systemImage: "externaldrive.badge.plus")
        }
        .accessibilityIdentifier("attachment-save-to-drive")
    }

    private func saveToDrive(_ attachment: Attachment) {
        let id = attachment.blobId.encoded
        guard savingToDrive.insert(id).inserted else { return }
        Task {
            defer { savingToDrive.remove(id) }
            let result = await AttachmentDriveSave.save(attachment, ofMessage: email.id, session: session)
            toasts.show(
                AttachmentDriveSave.toast(for: result, name: AttachmentLoader.fileName(for: attachment)) { [router, session] itemID in
                    router.driveItem = itemID
                    router.openDrive(for: session.features)
                })
        }
    }

    private func open(_ attachment: Attachment) {
        let id = attachment.blobId.encoded
        guard downloading.insert(id).inserted else { return }
        Task {
            defer { downloading.remove(id) }
            do {
                preview = PreviewItem(url: try await AttachmentLoader.download(attachment, session: session))
            } catch {
                attachmentFailure = LoadFailure(error).userMessage
            }
        }
    }
}

private extension LinkDecision {
    var isBlock: Bool {
        if case .block = self { return true }
        return false
    }
}
