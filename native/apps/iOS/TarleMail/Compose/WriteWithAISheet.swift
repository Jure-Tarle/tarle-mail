import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// "Write with AI", shaped like Gmail's "Help me write": the user says what the mail should say (or how the draft should
/// change); the assistant writes it. The suggestion can be edited, refined with a button or an own instruction, and
/// compared with the earlier versions. Nothing lands in the composer until the user taps Insert (or Replace).
struct WriteWithAISheet: View {
    /// What the user wrote so far, without signature and quoted original. Empty: a new text is written.
    let draft: String
    let subject: String
    /// The signature and the quoted mail below the user's text, passed on as context.
    let context: String
    /// Said to Siri: written as soon as the sheet opens.
    let initialInstruction: String?
    /// Opened by the "Refine Draft" swipe: the draft is polished at once.
    let polishes: Bool
    let onInsert: (AgentComposition, AgentComposeMode) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var model: ComposeWriteModel
    @State private var dictation: DictationModel
    @State private var instruction = ""
    @State private var refinement = ""
    @FocusState private var instructionFocused: Bool

    init(
        api: AgentAPI, mailboxID: String, draft: String, subject: String, context: String, instruction: String? = nil,
        polishes: Bool = false, onInsert: @escaping (AgentComposition, AgentComposeMode) -> Void
    ) {
        initialInstruction = instruction
        self.polishes = polishes
        self.draft = draft
        self.subject = subject
        self.context = context
        self.onInsert = onInsert
        _model = State(initialValue: ComposeWriteModel(api: api, mailboxID: mailboxID))
        _dictation = State(initialValue: DictationModel(api: api))
    }

    /// The instruction behind the "Refine Draft" swipe and the Polish suggestion.
    static let polishInstruction =
        "Polish this draft: fix spelling and grammar and make it clear and well structured. Keep the meaning, the tone and the language."

    private var revises: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var isWorking: Bool {
        if case .working = model.state { return true }
        return false
    }
    private var isBusy: Bool { isWorking || dictation.state == .recording || dictation.state == .transcribing }
    private var showsResult: Bool {
        if case .result = model.state { return true }
        return isWorking && model.current != nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if showsResult, let current = model.current {
                        resultView(current)
                    } else {
                        promptView
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(showsResult ? "Suggestion" : "Write with AI")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { close() }
                }
                ToolbarItem(placement: .confirmationAction) { confirmButton }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(isBusy)
        .task {
            if polishes {
                await model.write(Self.polishInstruction, draft: draft, subject: subject, context: context)
            } else if let initialInstruction {
                instruction = initialInstruction
                await model.write(initialInstruction, draft: draft, subject: subject, context: context)
            } else {
                instructionFocused = true
            }
        }
        .onDisappear {
            dictation.cancel()
            model.dismiss()
        }
    }

    // MARK: Prompt

    private var promptView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(revises ? "Say how your text should change." : "Say what the mail should say. Type it or speak it.")
                .font(TMTypography.secondary)
                .foregroundStyle(.secondary)
            if !suggestions.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(suggestions, id: \.self) { suggestion in
                            chip(Text(verbatim: suggestion)) { instruction = suggestion }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(
                    revises ? "For example: shorter and friendlier" : "For example: accept the invitation for Friday and ask about parking",
                    text: $instruction, axis: .vertical
                )
                .lineLimit(2...8)
                .focused($instructionFocused)
                .disabled(isBusy)
                .accessibilityIdentifier("write-ai-instruction")
                dictationButton
            }
            .padding(14)
            .glassEffect(.regular, in: .rect(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        instructionFocused ? AnyShapeStyle(Self.aiGradient) : AnyShapeStyle(.separator),
                        lineWidth: instructionFocused ? 1.5 : 0.5)
            }
            .animation(.smooth(duration: 0.2), value: instructionFocused)
            status
            if !model.versions.isEmpty {
                Button("Back to Suggestion", systemImage: "arrow.uturn.forward") { model.show(model.index) }
                    .font(TMTypography.secondary)
            }
        }
    }

    /// Ready-made instructions, by what the user is doing.
    private var suggestions: [String] {
        if revises {
            return [String(localized: "Polish"), String(localized: "Make it shorter"), String(localized: "Make it more formal")]
        }
        if !context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return [String(localized: "Accept"), String(localized: "Decline politely"), String(localized: "Ask for more details")]
        }
        return []
    }

    /// The assistant's colours, as on the assistant's input field.
    private static let aiGradient = LinearGradient(colors: [.purple, .blue, .cyan], startPoint: .leading, endPoint: .trailing)

    private var dictationButton: some View {
        Button {
            Task {
                if dictation.state == .recording {
                    await dictation.stop()
                } else {
                    instructionFocused = false
                    await dictation.start { text in
                        instruction = instruction.isEmpty ? text : instruction + " " + text
                    }
                }
            }
        } label: {
            Group {
                switch dictation.state {
                case .recording: Label("Stop and Use", systemImage: "stop.circle.fill")
                case .transcribing: Label("Transcribing…", systemImage: "waveform")
                default: Label("Speak Instead", systemImage: "mic.fill")
                }
            }
            .labelStyle(.iconOnly)
            .font(.title3)
            .frame(width: 32, height: 32)
        }
        .buttonStyle(.plain)
        .foregroundStyle(dictation.state == .recording ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
        .symbolEffect(.pulse, isActive: dictation.state == .recording)
        .disabled(dictation.state == .transcribing || isWorking)
        .accessibilityIdentifier("write-ai-dictate")
    }

    @ViewBuilder
    private var status: some View {
        switch (dictation.state, model.state) {
        case (.recording, _):
            Label("Listening… Tap the button again to finish.", systemImage: "mic.fill")
                .font(TMTypography.secondary).foregroundStyle(.secondary)
        case (.microphoneDenied, _):
            Label("Allow microphone access in Settings to dictate.", systemImage: "mic.slash")
                .font(TMTypography.secondary).foregroundStyle(.secondary)
        case (.failed(let message), _), (_, .failed(let message)):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(TMTypography.secondary).foregroundStyle(.red)
        case (_, .working):
            HStack(spacing: 8) {
                ProgressView()
                Text(model.current != nil || revises ? "Revising…" : "Writing…")
            }
            .font(TMTypography.secondary).foregroundStyle(.secondary)
            .accessibilityIdentifier("write-ai-working")
        default:
            EmptyView()
        }
    }

    // MARK: Result

    private func resultView(_ current: AgentComposition) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.versions.count > 1 { versionStepper }
            TextEditor(text: Binding(get: { model.current?.body ?? "" }, set: { model.edit($0) }))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 200)
                .padding(8)
                .background(.fill.tertiary, in: .rect(cornerRadius: 14, style: .continuous))
                .disabled(isWorking)
                .opacity(isWorking ? 0.5 : 1)
                .accessibilityLabel("Suggestion")
                .accessibilityIdentifier("write-ai-result")
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    chip(Text("Shorter")) { refine(String(localized: "Make it shorter")) }
                    chip(Text("Longer")) { refine(String(localized: "Make it longer and more detailed")) }
                    chip(Text("More Formal")) { refine(String(localized: "Make it more formal")) }
                    chip(Text("Friendlier")) { refine(String(localized: "Make it friendlier")) }
                    Button("New Instruction", systemImage: "arrow.counterclockwise") {
                        instruction = ""
                        model.backToInstruction()
                        instructionFocused = true
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .accessibilityIdentifier("write-ai-again")
                }
            }
            .scrollIndicators(.hidden)
            .disabled(isWorking)
            HStack(spacing: 8) {
                TextField("Refine, for example: mention that I bring wine", text: $refinement, axis: .vertical)
                    .lineLimit(1...4)
                    .submitLabel(.send)
                    .onSubmit { refine(refinement) }
                    .accessibilityIdentifier("write-ai-refine")
                Button {
                    refine(refinement)
                } label: {
                    Label("Refine", systemImage: "arrow.up.circle.fill")
                        .labelStyle(.iconOnly)
                        .font(.title2)
                }
                .disabled(refinement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
                .accessibilityIdentifier("write-ai-refine-send")
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .glassEffect(.regular, in: .capsule)
            status
        }
    }

    private var versionStepper: some View {
        HStack(spacing: 4) {
            Spacer()
            Button("Previous Version", systemImage: "chevron.left") { model.show(model.index - 1) }
                .disabled(model.index == 0)
            Text("Version \(model.index + 1) of \(model.versions.count)")
                .font(TMTypography.secondary.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("write-ai-version")
            Button("Next Version", systemImage: "chevron.right") { model.show(model.index + 1) }
                .disabled(model.index == model.versions.count - 1)
        }
        .labelStyle(.iconOnly)
        .disabled(isWorking)
    }

    private func chip(_ title: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) { title }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
    }

    private func refine(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isWorking else { return }
        refinement = ""
        Task { await model.refine(text, subject: subject, context: context) }
    }

    @ViewBuilder
    private var confirmButton: some View {
        if showsResult {
            Button(revises ? "Replace" : "Insert") {
                guard let composition = model.accept() else { return }
                onInsert(composition, revises ? .revise : .write)
                close()
            }
            .disabled(isWorking)
            .accessibilityIdentifier("write-ai-insert")
        } else {
            Button(revises ? "Revise" : "Write") {
                Task { await model.write(instruction, draft: draft, subject: subject, context: context) }
            }
            .disabled(instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isBusy)
            .accessibilityIdentifier("write-ai-go")
        }
    }

    private func close() {
        dictation.cancel()
        model.dismiss()
        dismiss()
    }
}
