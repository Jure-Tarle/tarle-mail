import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// The assistant chat, shared by the iOS sheet and the Mac inspector: the transcript, the input with dictation, and the
/// states before it (privacy notice, turned off, sign in again). The hosting view supplies navigation for links.
struct AssistantChatView: View {
    let chat: AgentChatModel
    let dictation: DictationModel
    let mailboxes: [MeProfile.Mailbox]
    /// The user's server: links in answers open only there (``AgentLink/init(answerURL:server:)``).
    let server: URL
    /// Asked outside the chat (Siri): sent when the conversation shows.
    let initialQuestion: String?
    let open: (AgentLink) -> Void

    @AppStorage("assistant.privacyNoticeAccepted") private var acceptedNotice = false
    @State private var input = ""
    @State private var askedInitialQuestion = false
    @State private var review: AgentReviewTarget?
    @State private var api: AgentAPI
    @FocusState private var inputFocused: Bool

    init(
        chat: AgentChatModel, dictation: DictationModel, mailboxes: [MeProfile.Mailbox], api: AgentAPI, server: URL,
        initialQuestion: String? = nil, open: @escaping (AgentLink) -> Void
    ) {
        self.initialQuestion = initialQuestion
        self.chat = chat
        self.dictation = dictation
        self.mailboxes = mailboxes
        self.server = server
        self.open = open
        _api = State(initialValue: api)
    }

    var body: some View {
        Group {
            if !acceptedNotice {
                AssistantPrivacyNotice { acceptedNotice = true }
            } else {
                switch chat.availability {
                case .unknown:
                    LoadingStateView()
                case .turnedOff:
                    EmptyStateView(
                        title: "Assistant Turned Off", systemImage: "sparkles",
                        message: "The administrator of your server turned the assistant off.")
                case .needsSignIn:
                    EmptyStateView(
                        title: "Sign In Again", systemImage: "person.badge.key",
                        message: "Your sign-in on this device predates the assistant. Sign out of this account and sign in again to use it.")
                case .failed:
                    EmptyStateView(
                        title: "Assistant Unavailable", systemImage: "wifi.exclamationmark",
                        message: "The assistant needs an internet connection.",
                        action: StateAction("Try Again") { Task { await chat.checkAvailability() } })
                case .available:
                    conversation
                }
            }
        }
        .task { if chat.availability == .unknown { await chat.checkAvailability() } }
        .sheet(item: $review) { target in
            AgentReviewView(model: AgentReviewModel(api: api, target: target)) { link in
                review = nil
                open(link)
            }
        }
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            if mailboxes.count > 1 {
                // The full address: several mailboxes can share a display name.
                Picker("Mailbox", selection: Bindable(chat).mailboxID) {
                    Text("All Mailboxes").tag(AgentChatModel.allMailboxes)
                    Divider()
                    ForEach(mailboxes) { mailbox in
                        Text(verbatim: mailbox.address).tag(mailbox.id)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.vertical, 4)
                .accessibilityIdentifier("assistant-mailbox")
                Divider()
            }
            transcript
            inputBar
        }
        .task {
            guard let initialQuestion, !askedInitialQuestion else { return }
            askedInitialQuestion = true
            chat.send(initialQuestion)
        }
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // A plain stack: a transcript is short, and a lazy one scrolls short of the end it has not measured.
                VStack(alignment: .leading, spacing: 12) {
                    if chat.items.isEmpty {
                        suggestions
                    }
                    ForEach(chat.items) { item in
                        row(item).id(item.id)
                    }
                    if chat.isResponding, !(chat.items.last.map(Self.isStreamingText) ?? false) {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("The assistant is answering")
                            .id("progress")
                    }
                    Color.clear.frame(height: 1).id(Self.endID)
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .onChange(of: chat.items.last) { _, _ in
                proxy.scrollTo(Self.endID, anchor: .bottom)
            }
            .onChange(of: chat.isResponding) { _, _ in
                proxy.scrollTo(Self.endID, anchor: .bottom)
            }
        }
    }

    private static let endID = "transcript-end"

    private static func isStreamingText(_ item: AgentChatModel.Item) -> Bool {
        if case .assistant = item.kind { return true }
        return false
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Ask about your mail, or have the assistant write or change a draft. It never sends without your review.", systemImage: "sparkles")
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
            ForEach(prompts, id: \.self) { prompt in
                Button {
                    chat.send(prompt)
                } label: {
                    Text(verbatim: prompt)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var prompts: [String] {
        var prompts = [String(localized: "Summarize my unread mail")]
        if chat.currentMessageID != nil { prompts.append(String(localized: "Draft a reply to this mail")) }
        prompts.append(String(localized: "Which mails still need an answer?"))
        return prompts
    }

    @ViewBuilder
    private func row(_ item: AgentChatModel.Item) -> some View {
        switch item.kind {
        case .user(let text):
            Text(verbatim: text)
                .textSelection(.enabled)
                .padding(10)
                .background(TMColor.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityLabel(Text("You: \(text)"))
        case .assistant(let text):
            Text(Self.markdown(text))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.openURL, OpenURLAction { url in
                    guard let link = AgentLink(answerURL: url, server: server) else { return .discarded }
                    follow(link)
                    return .handled
                })
        case .tool(let card):
            AssistantToolCardView(
                card: card,
                confirm: { Task { await chat.confirm(item.id) } },
                review: { review = $0 },
                open: follow)
        case .error(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.danger)
        }
    }

    /// A review opens here as a sheet; everything else goes to the hosting view.
    private func follow(_ link: AgentLink) {
        if case .review(let approvalID) = link { review = .approval(approvalID) } else { open(link) }
    }

    /// The answer's Markdown (bold, lists, links) as rich text; plain text when it does not parse.
    private static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    // MARK: Input

    /// One rounded glass field, as in Messages: the text, the microphone inside it, and a round send (or stop) button.
    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 4) {
            TextField("Ask the assistant", text: $input, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .focused($inputFocused)
                .onSubmit(send)
                .disabled(dictation.state == .recording || dictation.state == .transcribing)
                .padding(.leading, 14)
                .padding(.vertical, 9)
                .accessibilityIdentifier("assistant-input")
            dictationButton
            if chat.isResponding, input.isEmpty {
                Button {
                    chat.stop()
                } label: {
                    roundIcon("stop.fill", label: "Stop", filled: true)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("assistant-stop")
            } else {
                let isEmpty = input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button(action: send) {
                    roundIcon("arrow.up", label: "Send", filled: !isEmpty)
                }
                .buttonStyle(.plain)
                .disabled(isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityIdentifier("assistant-send")
            }
        }
        .padding(4)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(inputFocused ? AnyShapeStyle(Self.aiGradient) : AnyShapeStyle(.separator), lineWidth: inputFocused ? 1.5 : 0.5)
        }
        .animation(.smooth(duration: 0.2), value: inputFocused)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { dictationStatus }
    }

    /// The assistant's colours, used to outline the field while it has focus.
    private static let aiGradient = LinearGradient(
        colors: [.purple, .blue, .cyan], startPoint: .leading, endPoint: .trailing)

    /// A 32 pt round button face; filled with the accent colour when the action is ready.
    private func roundIcon(_ systemImage: String, label: LocalizedStringKey, filled: Bool) -> some View {
        Image(systemName: systemImage)
            .font(.body.weight(.semibold))
            .foregroundStyle(filled ? Color.white : Color.secondary)
            .frame(width: 32, height: 32)
            .background(filled ? AnyShapeStyle(.tint) : AnyShapeStyle(.fill.tertiary), in: Circle())
            .contentShape(Circle())
            .accessibilityLabel(Text(label))
    }

    private var dictationButton: some View {
        Button {
            Task {
                if dictation.state == .recording {
                    await dictation.stop()
                } else {
                    await dictation.start { text in
                        input = input.isEmpty ? text : input + " " + text
                        inputFocused = true
                    }
                }
            }
        } label: {
            Group {
                switch dictation.state {
                case .recording:
                    Image(systemName: "stop.circle.fill").foregroundStyle(.red).accessibilityLabel(Text("Stop Dictation"))
                case .transcribing:
                    Image(systemName: "waveform").foregroundStyle(.secondary).accessibilityLabel(Text("Transcribing"))
                default:
                    Image(systemName: "mic").foregroundStyle(.secondary).accessibilityLabel(Text("Dictate"))
                }
            }
            .font(.title3)
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .symbolEffect(.pulse, isActive: dictation.state == .recording)
        .disabled(dictation.state == .transcribing)
        .accessibilityIdentifier("assistant-dictate")
    }

    @ViewBuilder
    private var dictationStatus: some View {
        switch dictation.state {
        case .recording:
            statusLabel(String(localized: "Listening… Tap the button again to finish."), systemImage: "mic.fill")
        case .transcribing:
            statusLabel(String(localized: "Transcribing…"), systemImage: "waveform")
        case .microphoneDenied:
            statusLabel(String(localized: "Allow microphone access in Settings to dictate."), systemImage: "mic.slash")
        case .failed(let message):
            statusLabel(message, systemImage: "exclamationmark.triangle")
        case .idle:
            EmptyView()
        }
    }

    private func statusLabel(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(TMTypography.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.regularMaterial, in: Capsule())
            .offset(y: -34)
            .accessibilityAddTraits(.updatesFrequently)
    }

    private func send() {
        let text = input
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        input = ""
        chat.send(text)
    }
}

/// What the assistant does with mail, shown once before the first use.
struct AssistantPrivacyNotice: View {
    let accept: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "sparkles")
                    .font(.largeTitle)
                    .foregroundStyle(TMColor.accent)
                    .accessibilityHidden(true)
                Text("About the Assistant")
                    .font(TMTypography.screenTitle)
                    .accessibilityAddTraits(.isHeader)
                point("To answer, the assistant reads the mail it needs from your mailbox and sends it to the AI provider your server uses.", systemImage: "envelope.open")
                point("It saves drafts and suggests actions. Nothing is sent, moved or changed until you confirm it.", systemImage: "hand.raised")
                point("Dictation sends your recording to your server for transcription. The app keeps no audio.", systemImage: "mic")
                point("Conversations are stored on your server, where you can delete them.", systemImage: "tray.full")
                Button(action: accept) {
                    Text("Continue")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("assistant-accept-notice")
            }
            .padding()
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func point(_ text: LocalizedStringKey, systemImage: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(TMColor.accent)
                .frame(width: 28)
                .accessibilityHidden(true)
            Text(text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
