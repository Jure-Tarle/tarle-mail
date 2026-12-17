import PhotosUI
import SwiftUI
import TMDesign
import TMFeatures
import TMModel
import TMServerAPI
import UniformTypeIdentifiers

/// The composer (plans/02 I5.1): a sheet on the iPhone and a window on the iPad. `close` closes whichever it is.
struct ComposerView: View {
    let session: ComposeSession
    let close: () -> Void

    var body: some View {
        NavigationStack {
            if let model = session.model {
                ComposerForm(session: session, model: model, close: close)
            } else if let failure = session.failure {
                LoadFailureView(failure: failure) { Task { await session.load() } }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", action: close)
                        }
                    }
            } else {
                LoadingStateView("Preparing message…")
            }
        }
        .task { await session.load() }
    }
}

private struct RewriteTarget {
    var offset: Int
    var original: String
}

private struct Baseline {
    var recipients: Set<String>
    var subject: String
    var attachments: Int
    var text: String
}

private struct ComposerForm: View {
    let session: ComposeSession
    let model: ComposerModel
    let close: () -> Void

    @Environment(ComposeCoordinator.self) private var coordinator
    @Environment(LocalPreferences.self) private var preferences
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.fontResolutionContext) private var fontContext
    @State private var text = AttributedString()
    @State private var selection = AttributedTextSelection()
    @State private var baseline: Baseline?
    @State private var lastEditorText = AttributedString()
    @State private var didLoad = false
    @State private var showsCopies = false
    @State private var isConfirmingClose = false
    @State private var isScheduling = false
    @State private var isChoosingReminderDay = false
    @State private var isPickingTemplate = false
    @State private var isPickingPhoto = false
    @State private var isImportingFile = false
    @State private var isShowingCamera = false
    @State private var isScanning = false
    @State private var isAddingLink = false
    @State private var linkText = ""
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var attachmentFailure: String?
    @State private var sendError: String?
    @State private var lastPersisted: Draft?
    @State private var rewriter: RewriteModel?
    @State private var writeRequest: WriteRequest?
    @State private var aiSwipes = 0
    /// Where the passage being rewritten sits in the body, and what it said.
    @State private var rewriteTarget: RewriteTarget?
    @FocusState private var bodyFocused: Bool

    /// The message differs from what the composer started with: a reply or forward the user did not touch is not worth
    /// a question when it is closed.
    private var hasContent: Bool {
        guard let baseline else { return false }
        return Set((model.to + model.cc + model.bcc).map(\.id)) != baseline.recipients
            || model.subject != baseline.subject || model.attachments.count != baseline.attachments
            || RichText.plainText(from: text) != baseline.text
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // At accessibility sizes the bar has no room for the title between Cancel and the buttons: it moves here.
                if typeSize.isAccessibilitySize {
                    Text(titleKey)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.vertical, 10)
                    Divider()
                }
                fromRow
                Divider()
                RecipientFieldView(title: "To", field: .to, model: model, identifier: "composer-to")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .topTrailing) { if !typeSize.isAccessibilitySize { copiesButton } }
                // At accessibility sizes the button would cover the addresses: it gets a row of its own.
                if typeSize.isAccessibilitySize { copiesButton.frame(maxWidth: .infinity, alignment: .leading) }
                if showsCopies {
                    Divider()
                    RecipientFieldView(title: "Cc", field: .cc, model: model, identifier: "composer-cc")
                    Divider()
                    RecipientFieldView(title: "Bcc", field: .bcc, model: model, identifier: "composer-bcc")
                }
                Divider()
                TextField("Subject", text: Bindable(model).subject)
                    .padding(.vertical, 10)
                    .accessibilityIdentifier("composer-subject")
                Divider()
                notices
                attachmentList
                if let rewriter {
                    RewriteSuggestionView(model: rewriter) { applyRewrite($0) }
                        .padding(.vertical, 6)
                }
                TextEditor(text: $text, selection: $selection)
                    .focused($bodyFocused)
                    .scrollDisabled(true)
                    .frame(minHeight: 300)
                    .padding(.horizontal, -5)
                    .accessibilityLabel("Message")
                    .accessibilityIdentifier("composer-body")
                    .overlay(alignment: .topLeading) { if aiShortcut == .write { writeHint } }
                    // As in Gmail: a swipe from left to right across the message writes (empty) or polishes the draft.
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 24).onEnded { value in
                            let width = value.translation.width
                            guard let aiShortcut, width > 110, abs(value.translation.height) < width * 0.4 else { return }
                            aiSwipes += 1
                            startWriting(instruction: nil, polishes: aiShortcut == .refine)
                        })
                    .sensoryFeedback(.success, trigger: aiSwipes)
                    .accessibilityAction(named: aiShortcut == .refine ? Text("Refine Draft") : Text("Write with AI")) {
                        startWriting(instruction: nil, polishes: aiShortcut == .refine)
                    }
            }
            .padding(.horizontal)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if bodyFocused { keyboardBar }
        }
        .navigationTitle(titleKey)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: typeSize.isAccessibilitySize ? .title : nil)
        .toolbar { toolbar }
        .interactiveDismissDisabled(hasContent)
        .onDismissAttempt(isActive: hasContent) { isConfirmingClose = true }
        .confirmationDialog("Save this draft?", isPresented: $isConfirmingClose, titleVisibility: .visible) {
            Button("Save Draft") { finish(keepDraft: true) }
                .accessibilityIdentifier("composer-save-draft")
            Button("Delete Draft", role: .destructive) { finish(keepDraft: false) }
                .accessibilityIdentifier("composer-delete-draft")
            Button("Keep Editing", role: .cancel) {}
        }
        .sheet(isPresented: $isScheduling) {
            ScheduleSheet { date in scheduleSend(at: date) }
        }
        .sheet(isPresented: $isChoosingReminderDay) {
            ReminderDaySheet { day in session.reminder = .on(day) }
        }
        .sheet(item: $writeRequest) { request in
            WriteWithAISheet(
                api: session.account.services.api.agent, mailboxID: request.mailboxID, draft: request.draft,
                subject: model.subject, context: request.context, instruction: request.instruction, polishes: request.polishes
            ) { composition, _ in applyWritten(composition, replacing: request) }
        }
        .sheet(isPresented: $isPickingTemplate) {
            TemplateSheet(session: session.account) { template in insert(template) }
        }
        .photosPicker(isPresented: $isPickingPhoto, selection: $photoItems, maxSelectionCount: 10, matching: .any(of: [.images, .videos]))
        .fileImporter(isPresented: $isImportingFile, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            Task { await importFiles(result) }
        }
        .fullScreenCover(isPresented: $isShowingCamera) {
            CameraPicker { image in
                if let data = image.jpegData(compressionQuality: 0.85) {
                    add(AttachmentData(name: "Photo.jpg", type: "image/jpeg", data: data))
                }
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $isScanning) {
            DocumentScanner { data in add(AttachmentData(name: "Scan.pdf", type: "application/pdf", data: data)) }
                .ignoresSafeArea()
        }
        .alert("Add Link", isPresented: $isAddingLink) {
            TextField("https://", text: $linkText)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
            Button("Cancel", role: .cancel) {}
            Button("Add") { addLink() }
        }
        .alert(
            "Attachment", isPresented: Binding(get: { attachmentFailure != nil }, set: { if !$0 { attachmentFailure = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(verbatim: attachmentFailure ?? "")
        }
        .alert("Draft Changed on Another Device", isPresented: Binding(get: { model.conflict != nil }, set: { _ in })) {
            Button("Keep This Version") { resolveConflict(.keepMine) }
                .accessibilityIdentifier("composer-conflict-keep")
            Button("Load Other Version") { resolveConflict(.loadTheirs) }
                .accessibilityIdentifier("composer-conflict-load")
        } message: {
            if let conflict = model.conflict {
                Text("This draft was changed on another device at \(conflict.savedAt.formatted(date: .abbreviated, time: .shortened)). Keep the version on this device, or load the other one?")
            }
        }
        .onChange(of: model.sendFailure) { _, failure in sendError = failure?.userMessage }
        .alert("Could not send", isPresented: Binding(get: { sendError != nil }, set: { if !$0 { sendError = nil } })) {
            Button("OK") {}
        } message: {
            Text(verbatim: sendError ?? "")
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task {
                for item in items {
                    do {
                        if let photo = try await AttachmentFiles.photo(item) { await model.addAttachment(name: photo.name, type: photo.type, data: photo.data) }
                    } catch {
                        attachmentFailure = LoadFailure(error).userMessage
                    }
                }
            }
        }
        .onChange(of: text) { _, new in editorChanged(new) }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { Task { await saveNow() } }
        }
        .task { await load() }
        .task {
            // A moment after the last change the draft is on the device; the model saves it to the server as well.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                persist()
            }
        }
    }

    // MARK: Parts

    private var titleKey: LocalizedStringKey {
        switch session.request.kind {
        case .reply, .replyAll: "Reply"
        case .forward: "Forward"
        default: "New Message"
        }
    }

    @ViewBuilder
    private var fromRow: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
            Text("From")
                .font(TMTypography.body)
                .foregroundStyle(TMColor.secondaryLabel)
            if model.identities.count > 1 {
                // A menu rather than a Picker: the Picker's button wraps a long "Name <address>" over several lines
                // into the next row. The row shows the address on one line, like Mail; the choices show both.
                Menu {
                    Picker(
                        "From",
                        selection: Binding(
                            get: { model.selectedIdentityID },
                            set: { if let id = $0 { changeIdentity(id) } })
                    ) {
                        ForEach(model.identities) { identity in
                            if identity.name.isEmpty {
                                Text(verbatim: identity.email).tag(Optional(identity.id))
                            } else {
                                Text(verbatim: "\(identity.name)\n\(identity.email)").tag(Optional(identity.id))
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(verbatim: model.selectedIdentity?.email ?? "")
                            .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.up.chevron.down")
                            .imageScale(.small)
                            .accessibilityHidden(true)
                    }
                    .font(TMTypography.body)
                }
                .accessibilityLabel(Text("From"))
                .accessibilityValue(Text(verbatim: model.selectedIdentity.map(Self.sender) ?? ""))
                .accessibilityIdentifier("composer-from")
            } else if let identity = model.selectedIdentity {
                Text(verbatim: identity.email)
                    .font(TMTypography.body)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    .truncationMode(.middle)
                    .accessibilityLabel(Text("From"))
                    .accessibilityValue(Text(verbatim: Self.sender(identity)))
                    .accessibilityIdentifier("composer-from")
            } else if let failure = model.identityFailure {
                Text(verbatim: failure.userMessage).foregroundStyle(TMColor.danger)
            } else {
                Text("No sender available").foregroundStyle(TMColor.danger)
            }
            if !typeSize.isAccessibilitySize { Spacer() }
        }
        .padding(.vertical, 10)
    }

    /// "Name <address>", or the address alone when the identity has no name.
    private static func sender(_ identity: Identity) -> String {
        identity.name.isEmpty ? identity.email : "\(identity.name) <\(identity.email)>"
    }

    private var copiesButton: some View {
        Button {
            withAnimation(reduceMotion ? nil : .snappy) { showsCopies.toggle() }
        } label: {
            Text(showsCopies ? "Hide Cc/Bcc" : "Cc/Bcc")
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .font(TMTypography.secondary)
        .accessibilityIdentifier("composer-show-cc")
    }

    @ViewBuilder
    private var notices: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.sendsOnBehalf {
                Label("This message is sent on behalf of the shared mailbox.", systemImage: "person.2")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
            }
            if model.isPreparingDriveLinks {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Uploading to Drive…")
                }
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("composer-drive-preparing")
            }
            ForEach(Array(model.issues.enumerated()), id: \.offset) { _, issue in
                if let text = issueText(issue) {
                    Label(text, systemImage: "exclamationmark.circle")
                        .font(TMTypography.secondary)
                        .foregroundStyle(TMColor.danger)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func issueText(_ issue: ComposerIssue) -> String? {
        switch issue {
        case .noIdentity, .noRecipient: nil
        case .invalidRecipient(let address): String(localized: "“\(address)” is not an email address.")
        case .attachmentUploading(let name): String(localized: "\(name) is still uploading.")
        case .attachmentOverLimit(let name): String(localized: "\(name) is too large to attach.")
        }
    }

    @ViewBuilder
    private var attachmentList: some View {
        if !model.attachments.isEmpty {
            VStack(spacing: 8) {
                ForEach(model.attachments) { attachment in
                    AttachmentRow(attachment: attachment, model: model)
                }
            }
            .padding(.vertical, 8)
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            // The close symbol of iOS sheets: a word like "Abbrechen" takes the room the title needs.
            Button("Cancel", systemImage: "xmark", role: .cancel) {
                if hasContent { isConfirmingClose = true } else { finish(keepDraft: false) }
            }
            .labelStyle(.iconOnly)
            .accessibilityIdentifier("composer-cancel")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            // One menu for the secondary actions: Cancel, the title and the Send button then fit in the bar.
            Menu {
                Menu {
                    Button {
                        isPickingPhoto = true
                    } label: {
                        Label("Photo Library", systemImage: "photo")
                    }
                    Button {
                        isImportingFile = true
                    } label: {
                        Label("Choose File", systemImage: "doc")
                    }
                    .accessibilityIdentifier("attach-file")
                    if CameraPicker.isAvailable {
                        Button {
                            isShowingCamera = true
                        } label: {
                            Label("Take Photo", systemImage: "camera")
                        }
                    }
                    if DocumentScanner.isAvailable {
                        Button {
                            isScanning = true
                        } label: {
                            Label("Scan Document", systemImage: "doc.viewfinder")
                        }
                    }
                    Button {
                        Task { await pasteFromClipboard() }
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                    }
                } label: {
                    Label("Attach", systemImage: "paperclip")
                }
                .accessibilityIdentifier("composer-attach")
                if session.account.features.extras {
                    sendLaterMenu
                        .disabled(!model.canSend)
                    Button {
                        isPickingTemplate = true
                    } label: {
                        Label("Insert Template…", systemImage: "doc.text")
                    }
                    .accessibilityIdentifier("composer-insert-template")
                    reminderMenu
                }
                if session.account.features.agent {
                    Button(action: startWriting) {
                        Label("Write with AI…", systemImage: "mic.badge.plus")
                    }
                    .accessibilityIdentifier("composer-write-ai")
                    Menu {
                        RewriteMenuContent { startRewrite($0, language: $1) }
                    } label: {
                        Label("Rewrite with AI", systemImage: "sparkles")
                    }
                    .accessibilityIdentifier("composer-rewrite")
                }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .accessibilityIdentifier("composer-more")
            Button {
                send()
            } label: {
                Label("Send", systemImage: "arrow.up.circle.fill")
            }
            .disabled(!model.canSend)
            .accessibilityIdentifier("composer-send")
        }
    }

    /// The bar above the keyboard: three glass groups with room between them and a gap to the keys.
    /// Its own view rather than a `.keyboard` toolbar, which merges everything into one capsule flush on the keys.
    private var keyboardBar: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                if preferences.composeFormat == .rich {
                    barGroup {
                        formattingButton("Bold", systemImage: "bold", isOn: typing.bold) { toggleBold() }
                        formattingButton("Italic", systemImage: "italic", isOn: typing.italic) { toggleItalic() }
                        formattingButton("Underline", systemImage: "underline", isOn: typing.underline) { toggleUnderline() }
                    }
                    barGroup {
                        formattingButton("Link", systemImage: "link", isOn: typing.link != nil) {
                            linkText = ""
                            isAddingLink = true
                        }
                        stylesMenu
                        Button(action: clearFormatting) {
                            Label("Clear Formatting", systemImage: "eraser")
                                .labelStyle(.iconOnly)
                                .frame(width: 40, height: 40)
                        }
                        .accessibilityIdentifier("format-clear")
                    }
                }
                Spacer(minLength: 0)
                barGroup {
                    if session.account.features.agent {
                        // One tap opens Write with AI; the rewrite choices stay in More and in the sheet.
                        Button(action: startWriting) {
                            Label("Write with AI…", systemImage: "sparkles")
                                .labelStyle(.iconOnly)
                                .frame(width: 40, height: 40)
                        }
                        .accessibilityIdentifier("keyboard-rewrite")
                    } else {
                        Button { bodyFocused = false } label: {
                            Label("Done", systemImage: "keyboard.chevron.compact.down")
                                .labelStyle(.iconOnly)
                                .frame(width: 40, height: 40)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            .font(.body.weight(.medium))
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private func barGroup(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 2) { content() }
            .padding(.horizontal, 6)
            .glassEffect(.regular.interactive(), in: .capsule)
    }

    /// Everything that does not fit on the bar: strikethrough, highlighter, text colour and lists.
    private var stylesMenu: some View {
        Menu {
            Toggle(isOn: Binding(get: { typing.strike }, set: { _ in toggleStrike() })) {
                Label("Strikethrough", systemImage: "strikethrough")
            }
            Menu {
                ForEach(RichText.Marker.allCases) { marker in
                    Button { setMarker(marker) } label: {
                        Label { Text(marker.title) } icon: { swatch(marker.color) }
                    }
                }
                Divider()
                Button { setMarker(nil) } label: { Label("No Highlight", systemImage: "circle.slash") }
            } label: {
                Label("Highlight", systemImage: "highlighter")
            }
            Menu {
                ForEach(RichText.Ink.allCases) { ink in
                    Button { setInk(ink) } label: {
                        Label { Text(ink.title) } icon: { swatch(ink.color) }
                    }
                }
                Divider()
                Button { setInk(nil) } label: { Label("Default Color", systemImage: "circle.slash") }
            } label: {
                Label("Text Color", systemImage: "paintpalette")
            }
            Divider()
            Button { toggleList(.bulleted) } label: { Label("Bulleted List", systemImage: "list.bullet") }
            Button { toggleList(.numbered) } label: { Label("Numbered List", systemImage: "list.number") }
        } label: {
            Label("More Styles", systemImage: "textformat")
                .labelStyle(.iconOnly)
                .frame(width: 40, height: 40)
        }
        .accessibilityIdentifier("format-styles")
    }

    /// A colour dot for menus, which only show template images otherwise.
    private func swatch(_ color: Color) -> Image {
        let size = CGSize(width: 18, height: 18)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            UIColor(color).setFill()
            UIBezierPath(ovalIn: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)).fill()
        }
        return Image(uiImage: image.withRenderingMode(.alwaysOriginal))
    }

    private func formattingButton(_ title: LocalizedStringKey, systemImage: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .symbolVariant(isOn ? .fill : .none)
                .fontWeight(isOn ? .bold : .regular)
                .foregroundStyle(isOn ? Color.accentColor : Color.primary)
                .frame(width: 40, height: 40)
                .contentShape(.rect)
        }
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("format-\(systemImage)")
    }

    // MARK: Formatting

    private var typing: RichText.Style {
        let attributes = selection.typingAttributes(in: text)
        let resolved = (attributes.font ?? .default).resolve(in: fontContext)
        return RichText.Style(
            bold: resolved.isBold, italic: resolved.isItalic, underline: attributes.underlineStyle != nil,
            strike: attributes.strikethroughStyle != nil, link: attributes.link)
    }

    private func toggleBold() {
        text.transformAttributes(in: &selection) { container in
            let font = container.font ?? .default
            container.font = font.bold(!font.resolve(in: fontContext).isBold)
        }
    }

    private func toggleItalic() {
        text.transformAttributes(in: &selection) { container in
            let font = container.font ?? .default
            container.font = font.italic(!font.resolve(in: fontContext).isItalic)
        }
    }

    private func addLink() {
        var value = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.contains("://"), !value.hasPrefix("mailto:") { value = "https://" + value }
        guard let url = URL(string: value), url.host() != nil || url.scheme == "mailto" else { return }
        text.transformAttributes(in: &selection) { $0.link = url }
    }

    private func toggleUnderline() {
        text.transformAttributes(in: &selection) { $0.underlineStyle = $0.underlineStyle == nil ? .single : nil }
    }

    private func toggleStrike() {
        text.transformAttributes(in: &selection) { $0.strikethroughStyle = $0.strikethroughStyle == nil ? .single : nil }
    }

    private func setMarker(_ marker: RichText.Marker?) {
        text.transformAttributes(in: &selection) { $0.backgroundColor = marker?.color }
    }

    private func setInk(_ ink: RichText.Ink?) {
        text.transformAttributes(in: &selection) { $0.foregroundColor = ink?.color }
    }

    private func clearFormatting() {
        text.transformAttributes(in: &selection) { container in
            container.font = nil
            container.underlineStyle = nil
            container.strikethroughStyle = nil
            container.link = nil
            container.backgroundColor = nil
            container.foregroundColor = nil
        }
    }

    /// Turns the paragraphs the selection touches into a list, or back; the cursor ends after the last of them.
    private func toggleList(_ kind: RichText.ListKind) {
        let bounds: (Int, Int)
        switch selection.indices(in: text) {
        case .insertionPoint(let index):
            let offset = text.characters.distance(from: text.startIndex, to: index)
            bounds = (offset, offset)
        case .ranges(let ranges):
            guard let first = ranges.ranges.first, let last = ranges.ranges.last else { return }
            bounds = (text.characters.distance(from: text.startIndex, to: first.lowerBound),
                      text.characters.distance(from: text.startIndex, to: last.upperBound))
        }
        let characters = Array(text.characters)
        let lineOf = { (offset: Int) in characters[..<min(offset, characters.count)].count { $0 == "\n" } }
        let lines = lineOf(bounds.0)...lineOf(bounds.1)
        text = RichText.togglingList(kind, in: text, lines: lines)
        let all = String(text.characters).split(separator: "\n", omittingEmptySubsequences: false)
        let end = all.prefix(lines.upperBound + 1).reduce(0) { $0 + $1.count + 1 } - 1
        selection = AttributedTextSelection(insertionPoint: text.characters.index(text.startIndex, offsetBy: max(0, min(end, text.characters.count))))
    }

    // MARK: Editor and model

    private func load() async {
        guard !didLoad else { return }
        didLoad = true
        if session.reminder == nil, session.account.features.extras { session.reminder = preferences.replyReminder }
        let html = model.htmlBody
        text = html.isEmpty ? AttributedString(model.textBody) : RichText.attributed(fromHTML: html)
        lastEditorText = text
        // A new message, a resumed draft and shared content count as content from the start.
        switch session.request.kind {
        case .resume, .shared:
            baseline = Baseline(recipients: [], subject: "", attachments: 0, text: "")
        case .new, .reply, .replyAll, .forward, .mailto:
            baseline = Baseline(
                recipients: Set((model.to + model.cc + model.bcc).map(\.id)), subject: model.subject,
                attachments: model.attachments.count, text: RichText.plainText(from: text))
        }
        selection = AttributedTextSelection(insertionPoint: text.startIndex)
        showsCopies = !model.cc.isEmpty || !model.bcc.isEmpty
        if session.request.writesWithAI == true, session.account.features.agent {
            startWriting(instruction: session.request.aiInstruction)
        }
    }

    /// The editor is the source of the body; the model gets HTML and plain text after each change. Loading the text
    /// does not count as a change, so an untouched reply is not saved.
    private func editorChanged(_ new: AttributedString) {
        guard didLoad, new != lastEditorText else { return }
        lastEditorText = new
        // Plain text as the default format sends no HTML part.
        let html = preferences.composeFormat == .plain ? "" : RichText.html(from: new, context: fontContext)
        model.setBody(html: html, text: RichText.plainText(from: new))
    }

    /// The other version replaces the model's content: the editor shows it too.
    private func resolveConflict(_ choice: DraftConflictChoice) {
        Task {
            let before = model.htmlBody
            await model.resolveConflict(choice)
            if choice == .loadTheirs, model.htmlBody != before {
                text = RichText.attributed(fromHTML: model.htmlBody)
                lastEditorText = text
                selection = AttributedTextSelection(insertionPoint: text.startIndex)
            }
        }
    }

    private func changeIdentity(_ id: IdentityID) {
        let before = model.htmlBody
        model.selectIdentity(id)
        if model.htmlBody != before {
            text = RichText.attributed(fromHTML: model.htmlBody)
            lastEditorText = text
        }
    }

    private func insert(_ template: TemplateContent) {
        if model.subject.isEmpty, let subject = template.subject { model.subject = subject }
        var piece = RichText.attributed(fromHTML: template.html ?? "")
        if template.html == nil { piece = AttributedString(template.text ?? "") }
        if !text.characters.isEmpty, text.characters.last != "\n" { text.append(AttributedString("\n")) }
        text.append(piece)
    }

    // MARK: Write with AI

    /// The grey hint in the empty first line, gone as soon as the user types.
    private var writeHint: some View {
        Label("Swipe right to write with AI", systemImage: "sparkles")
            .font(.body)
            .foregroundStyle(.tertiary)
            .padding(.top, 8)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// Opens "Write with AI" for the part of the body the user wrote; signature and quoted original go along as context.
    private func startWriting() {
        startWriting(instruction: nil)
    }

    /// What a swipe across the message does: write while the user's part is empty, refine from 12 words on (as in
    /// Gmail), nothing in between.
    private var aiShortcut: AIShortcut? {
        guard session.account.features.agent, model.selectedIdentityID?.mailboxId != nil, rewriter == nil, writeRequest == nil, didLoad else {
            return nil
        }
        let plain = String(text.characters)
        let own = plain.prefix(RewriteModel.ownLength(of: plain, openedWith: baseline?.text ?? ""))
        let words = own.split(whereSeparator: \.isWhitespace).count
        if words == 0 { return .write }
        return words >= 12 ? .refine : nil
    }

    /// `instruction` (from Siri) is written at once; `polishes` (the "Refine Draft" swipe) polishes the draft at once.
    private func startWriting(instruction: String?, polishes: Bool = false) {
        guard let mailboxID = model.selectedIdentityID?.mailboxId else { return }
        let plain = String(text.characters)
        let own = RewriteModel.ownLength(of: plain, openedWith: baseline?.text ?? "")
        let draft = String(plain.prefix(own))
        bodyFocused = false
        writeRequest = WriteRequest(
            mailboxID: mailboxID, draft: draft, context: String(plain.dropFirst(own)), instruction: instruction,
            polishes: polishes)
    }

    /// Puts the written text in place of the user's part, if the body did not change meanwhile; fills an empty subject.
    private func applyWritten(_ composition: AgentComposition, replacing request: WriteRequest) {
        let characters = text.characters
        let length = request.draft.count
        guard characters.count >= length, String(characters.prefix(length)) == request.draft else { return rewriteMoved() }
        let end = characters.index(characters.startIndex, offsetBy: length)
        var written = composition.body.trimmingCharacters(in: .whitespacesAndNewlines)
        // The gap to the signature or the quoted original stays.
        let gap = String(request.draft.reversed().prefix { $0.isWhitespace }.reversed())
        if !request.context.isEmpty { written += gap.isEmpty ? "\n\n" : gap }
        text.replaceSubrange(characters.startIndex..<end, with: AttributedString(written))
        if model.subject.trimmingCharacters(in: .whitespaces).isEmpty, let subject = composition.subject { model.subject = subject }
    }

    // MARK: Rewrite with AI

    /// Rewrites the selection, or without one the part of the body the user wrote (not the quoted original).
    private func startRewrite(_ action: AgentRewriteAction, language: String?) {
        guard let mailboxID = model.selectedIdentityID?.mailboxId else { return }
        let characters = text.characters
        var offset = 0
        var length = RewriteModel.ownLength(of: String(characters), openedWith: baseline?.text ?? "")
        if case .ranges(let ranges) = selection.indices(in: text), let range = ranges.ranges.first, !range.isEmpty {
            offset = characters.distance(from: characters.startIndex, to: range.lowerBound)
            length = characters.distance(from: range.lowerBound, to: range.upperBound)
        }
        let start = characters.index(characters.startIndex, offsetBy: offset)
        let original = String(characters[start..<characters.index(start, offsetBy: length)])
        guard RewriteModel.canRewrite(original) else {
            toasts.show(Toast(message: String(localized: "Write or select some text to rewrite.")))
            return
        }
        let rewriter = rewriter ?? RewriteModel(api: session.account.services.api.agent, mailboxID: mailboxID)
        self.rewriter = rewriter
        rewriteTarget = RewriteTarget(offset: offset, original: original)
        bodyFocused = false
        Task { await rewriter.rewrite(original, action: action, language: language) }
    }

    /// Puts the suggestion in place of the passage, if the passage is still there unchanged.
    private func applyRewrite(_ rewritten: String) {
        guard let target = rewriteTarget else { return }
        rewriteTarget = nil
        let characters = text.characters
        guard characters.count >= target.offset + target.original.count else { return rewriteMoved() }
        let start = characters.index(characters.startIndex, offsetBy: target.offset)
        let end = characters.index(start, offsetBy: target.original.count)
        guard String(characters[start..<end]) == target.original else { return rewriteMoved() }
        // The model drops surrounding blank lines; the gap to the quoted original stays.
        let trailing = String(target.original.reversed().prefix { $0.isWhitespace }.reversed())
        text.replaceSubrange(start..<end, with: AttributedString(rewritten.trimmingCharacters(in: .whitespacesAndNewlines) + trailing))
    }

    private func rewriteMoved() {
        toasts.show(Toast(message: String(localized: "The text changed in the meantime. Rewrite it again.")))
    }

    // MARK: Attachments

    private func add(_ attachment: AttachmentData) {
        Task { await model.addAttachment(name: attachment.name, type: attachment.type, data: attachment.data) }
    }

    private func importFiles(_ result: Result<[URL], Error>) async {
        switch result {
        case .success(let urls):
            for url in urls {
                do {
                    let file = try AttachmentFiles.importFile(at: url)
                    await model.addAttachment(name: file.name, type: file.type, data: file.data)
                } catch {
                    attachmentFailure = error.localizedDescription
                }
            }
        case .failure(let error):
            attachmentFailure = error.localizedDescription
        }
    }

    private func pasteFromClipboard() async {
        let pasted = await AttachmentFiles.pasted(UIPasteboard.general.itemProviders)
        if pasted.isEmpty {
            attachmentFailure = String(localized: "The clipboard has no image or document to attach.")
        }
        for item in pasted { await model.addAttachment(name: item.name, type: item.type, data: item.data) }
    }

    // MARK: Draft, send, close

    /// Writes the draft to the device when it differs from what was written last.
    private func persist() {
        guard coordinator.isOpen(session), model.sendState == .editing, hasContent, var draft = model.makeDraft() else { return }
        draft.updatedAt = .distantPast
        guard draft != lastPersisted else { return }
        lastPersisted = draft
        draft.updatedAt = .now
        coordinator.vault.write(draft, account: session.account.id, id: session.id)
    }

    /// Going to the background: the device copy and the server copy are both brought up to date before the system may
    /// end the app.
    private func saveNow() async {
        let work = BackgroundWork("tm.autosave")
        defer { work.end() }
        persist()
        if hasContent { await model.autosaveIfNeeded() }
    }

    private func send() {
        bodyFocused = false
        Task {
            await model.send()
            if case .sending = model.sendState {
                coordinator.didQueueSend(session)
                close()
            }
        }
    }

    private func finish(keepDraft: Bool) {
        Task {
            await coordinator.finish(session, keepDraft: keepDraft && hasContent)
            close()
        }
    }
}

// MARK: Attachment row

private struct AttachmentRow: View {
    let attachment: ComposerAttachment
    let model: ComposerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                switch attachment.state {
                case .uploading: ProgressView()
                case .uploaded: Image(systemName: "paperclip").foregroundStyle(TMColor.secondaryLabel)
                case .overLimit where attachment.sendAsDriveLink:
                    Image(systemName: "link").foregroundStyle(TMColor.secondaryLabel)
                case .overLimit, .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(TMColor.danger)
                }
                VStack(alignment: .leading) {
                    Text(verbatim: attachment.name).font(TMTypography.body).lineLimit(1)
                    Text(attachment.size.formatted(.byteCount(style: .file)))
                        .font(TMTypography.secondary)
                        .foregroundStyle(TMColor.secondaryLabel)
                }
                Spacer()
                Button {
                    model.removeAttachment(attachment.id)
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(TMColor.secondaryLabel)
                }
                .accessibilityLabel("Remove \(attachment.name)")
            }
            switch attachment.state {
            case .overLimit(let canUseDrive):
                if canUseDrive {
                    Toggle(
                        "Send as a Drive link",
                        isOn: Binding(get: { attachment.sendAsDriveLink }, set: { model.setDriveLink($0, for: attachment.id) })
                    )
                    .font(TMTypography.secondary)
                    .accessibilityIdentifier("drive-link-toggle")
                    if attachment.sendAsDriveLink {
                        Text("Anyone who has the link can open the file. The link does not expire.")
                            .font(TMTypography.secondary)
                            .foregroundStyle(TMColor.secondaryLabel)
                            .accessibilityIdentifier("drive-link-notice")
                        driveLinkStatus
                    }
                } else {
                    Text("This file is larger than the account allows. Remove it or share it another way.")
                        .font(TMTypography.secondary)
                        .foregroundStyle(TMColor.danger)
                }
            case .failed(let failure):
                Text(verbatim: failure.userMessage).font(TMTypography.secondary).foregroundStyle(TMColor.danger)
            case .uploaded where attachment.suggestsDriveLink:
                Text("This is a large file. A Drive link is easier on the recipient.")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
            default:
                EmptyView()
            }
        }
        .padding(10)
        .background(TMColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("attachment-\(attachment.name)")
    }

    /// The upload to Drive that follows the choice, and the link it ends in.
    @ViewBuilder
    private var driveLinkStatus: some View {
        switch attachment.driveLink {
        case .none:
            EmptyView()
        case .uploading(let fraction):
            VStack(alignment: .leading, spacing: 4) {
                Text("Uploading to Drive…")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
                ProgressView(value: fraction)
                    .accessibilityIdentifier("drive-link-progress")
            }
        case .uploaded:
            Label("Uploaded to Drive, private until you send", systemImage: "icloud.and.arrow.up")
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
                .accessibilityIdentifier("drive-link-uploaded")
        case .ready:
            Label("Drive link ready", systemImage: "checkmark.circle.fill")
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
                .accessibilityIdentifier("drive-link-ready")
        case .failed(let failure):
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: failure.userMessage)
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.danger)
                Button("Try Again") { model.retryDriveLink(for: attachment.id) }
                    .font(TMTypography.secondary)
                    .accessibilityIdentifier("drive-link-retry")
            }
        }
    }
}

// MARK: Send later and reminder

extension ComposerForm {
    /// As in Mail: tonight at 9 PM and tomorrow at 8 AM send right away from the menu; the calendar picks any time.
    @ViewBuilder
    fileprivate var sendLaterMenu: some View {
        Menu {
            ForEach(SendLaterChoice.choices(at: .now), id: \.self) { choice in
                Button {
                    scheduleSend(at: choice.date)
                } label: {
                    let time = choice.date.formatted(date: .omitted, time: .shortened)
                    switch choice.kind {
                    case .tonight: Label("Tonight at \(time)", systemImage: "moon")
                    case .tomorrowMorning: Label("Tomorrow at \(time)", systemImage: "sunrise")
                    }
                }
                .accessibilityIdentifier("send-later-\(choice.kind == .tonight ? "tonight" : "tomorrowMorning")")
            }
            Button {
                isScheduling = true
            } label: {
                Label("Choose Date and Time…", systemImage: "calendar")
            }
            .accessibilityIdentifier("send-later-custom")
        } label: {
            Label("Send Later", systemImage: "clock")
        }
        .accessibilityIdentifier("composer-send-later")
    }

    /// When nobody has replied by the chosen day, the message comes back on top of All Inboxes.
    @ViewBuilder
    fileprivate var reminderMenu: some View {
        let current = session.reminder ?? .off
        Menu {
            Section("If nobody has replied by then, the message comes back on top of All Inboxes.") {
                ForEach(ReplyReminder.defaults, id: \.self) { choice in
                    Button {
                        session.reminder = choice
                    } label: {
                        if choice == current {
                            Label(choice.title, systemImage: "checkmark")
                        } else {
                            Text(choice.title)
                        }
                    }
                    .accessibilityIdentifier("reminder-\(choice.storedName)")
                }
                Button {
                    isChoosingReminderDay = true
                } label: {
                    if case .on = current {
                        Label(current.title, systemImage: "checkmark")
                    } else {
                        Text("Choose Date…")
                    }
                }
                .accessibilityIdentifier("reminder-custom")
            }
        } label: {
            Label {
                Text("Remind If No Reply")
                Text(current.title)
            } icon: {
                Image(systemName: current == .off ? "bell.slash" : "bell")
            }
        }
        .accessibilityIdentifier("composer-reminder")
    }

    fileprivate func scheduleSend(at date: Date) {
        let days = session.reminder?.days(from: date)
        Task {
            await model.schedule(at: date, followUpDays: days)
            if case .scheduled = model.sendState {
                var message = String(localized: "Scheduled for \(date.formatted(date: .abbreviated, time: .shortened))")
                if days != nil { message += " " + String(localized: "Reminder set.") }
                toasts.show(Toast(message: message))
                await coordinator.finish(session, keepDraft: false)
                close()
            }
        }
    }
}

extension ReplyReminder {
    var title: String {
        switch self {
        case .off: String(localized: "Off")
        case .tomorrow: String(localized: "Tomorrow")
        case .threeDays: String(localized: "In 3 Days")
        case .endOfWeek: String(localized: "End of Week (Sunday)")
        case .on(let day): String(localized: "On \(day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))")
        }
    }
}

private struct ReminderDaySheet: View {
    let onPick: (Date) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var day = Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now

    var body: some View {
        NavigationStack {
            Form {
                DatePicker(
                    "Remind on", selection: $day,
                    in: (Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now)...ReplyReminder.latestDay(from: .now),
                    displayedComponents: [.date])
                    .datePickerStyle(.graphical)
            }
            .navigationTitle("Remind If No Reply")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                        onPick(day)
                    }
                    .accessibilityIdentifier("reminder-confirm")
                }
            }
        }
        .presentationDetents([.large])
    }
}

// MARK: Schedule and templates

private struct ScheduleSheet: View {
    let onSchedule: (Date) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var date = Calendar.current.date(byAdding: .hour, value: 1, to: .now) ?? .now

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Send at", selection: $date, in: Date.now.addingTimeInterval(60)..., displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.graphical)
            }
            .navigationTitle("Send Later")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Schedule") {
                        dismiss()
                        onSchedule(date)
                    }
                    .accessibilityIdentifier("schedule-confirm")
                }
            }
        }
        .presentationDetents([.large])
    }
}

struct TemplateContent: Identifiable {
    var id: String
    var subject: String?
    var html: String?
    var text: String?
}

private struct TemplateSheet: View {
    let session: AccountSession
    let onPick: (TemplateContent) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var state: LoadState = .loading

    private enum LoadState {
        case loading
        case loaded([TemplateContent])
        case failed(LoadFailure)
    }

    var body: some View {
        NavigationStack {
            Group {
                switch state {
                case .loading:
                    LoadingStateView("Loading templates…")
                case .failed(let failure):
                    LoadFailureView(failure: failure) { Task { await load() } }
                case .loaded(let templates) where templates.isEmpty:
                    EmptyStateView(title: "No templates", systemImage: "doc.text", message: "Templates you save in Tarle Mail show up here.")
                case .loaded(let templates):
                    List(templates) { template in
                        Button {
                            dismiss()
                            onPick(template)
                        } label: {
                            Text(verbatim: template.subject ?? String(localized: "Untitled"))
                        }
                        .accessibilityIdentifier("template-\(template.id)")
                    }
                }
            }
            .navigationTitle("Templates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .task { await load() }
        }
        .presentationDetents([.medium, .large])
    }

    private func load() async {
        state = .loading
        do {
            let templates = try await session.services.api.mailExtras.templates()
            state = .loaded(templates.map { TemplateContent(id: $0.id, subject: $0.subject, html: $0.htmlBody, text: $0.textBody) })
        } catch {
            state = .failed(LoadFailure(error))
        }
    }
}

private enum AIShortcut { case write, refine }

/// What "Write with AI" works on: the user's part of the body and what follows it.
private struct WriteRequest: Identifiable {
    let id = UUID()
    let mailboxID: String
    let draft: String
    let context: String
    let instruction: String?
    var polishes = false
}
