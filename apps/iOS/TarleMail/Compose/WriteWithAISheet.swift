import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// "Write with AI": the user types or speaks what the mail should say (or how the draft should change); the
/// assistant writes it, and nothing lands in the composer until the user taps Insert.
struct WriteWithAISheet: View {
    /// What the user wrote so far, without signature and quoted original. Empty: a new text is written.
    let draft: String
    let subject: String
    /// The signature and the quoted mail below the user's text, passed on as context.
    let context: String
    /// Said to Siri: written as soon as the sheet opens.
    let initialInstruction: String?
    let onInsert: (AgentComposition, AgentComposeMode) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var model: ComposeWriteModel
    @State private var dictation: DictationModel
    @State private var instruction = ""
    @FocusState private var instructionFocused: Bool

    init(
        api: AgentAPI, mailboxID: String, draft: String, subject: String, context: String, instruction: String? = nil,
        onInsert: @escaping (AgentComposition, AgentComposeMode) -> Void
    ) {
        initialInstruction = instruction
        self.draft = draft
        self.subject = subject
        self.context = context
        self.onInsert = onInsert
        _model = State(initialValue: ComposeWriteModel(api: api, mailboxID: mailboxID))
        _dictation = State(initialValue: DictationModel(api: api))
    }

    private var revises: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var isBusy: Bool {
        if case .working = model.state { return true }
        return dictation.state == .recording || dictation.state == .transcribing
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch model.state {
                    case .result(let composition, _):
                        resultView(composition)
                    default:
                        promptView
                    }
                }
                .padding()
            }
            .navigationTitle("Write with AI")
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
            if let initialInstruction {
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
        VStack(alignment: .leading, spacing: 16) {
            Text(revises ? "Say how your text should change." : "Say what the mail should say. Type it or speak it.")
                .font(TMTypography.secondary)
                .foregroundStyle(.secondary)
            TextField(
                revises ? "For example: shorter and friendlier" : "For example: accept the invitation for Friday and ask about parking",
                text: $instruction, axis: .vertical
            )
            .lineLimit(3...10)
            .focused($instructionFocused)
            .disabled(isBusy)
            .padding(14)
            .padding(.leading, 26)
            .overlay(alignment: .topLeading) {
                Image(systemName: "sparkles")
                    .foregroundStyle(Self.aiGradient)
                    .padding(.top, 16)
                    .padding(.leading, 14)
                    .accessibilityHidden(true)
            }
            .glassEffect(.regular, in: .rect(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        instructionFocused ? AnyShapeStyle(Self.aiGradient) : AnyShapeStyle(.separator),
                        lineWidth: instructionFocused ? 1.5 : 0.5)
            }
            .animation(.smooth(duration: 0.2), value: instructionFocused)
            .accessibilityIdentifier("write-ai-instruction")
            dictationButton
            status
        }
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
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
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
                Text(revises ? "Revising…" : "Writing…")
            }
            .font(TMTypography.secondary).foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }

    private var isWorking: Bool {
        if case .working = model.state { return true }
        return false
    }

    // MARK: Result

    private func resultView(_ composition: AgentComposition) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let subject = composition.subject {
                LabeledContent("Subject", value: subject)
                    .font(TMTypography.secondary)
            }
            Text(composition.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.fill.tertiary, in: .rect(cornerRadius: 12))
                .accessibilityIdentifier("write-ai-result")
            Button("Change Instruction", systemImage: "arrow.uturn.backward") { model.dismiss() }
                .accessibilityIdentifier("write-ai-again")
        }
    }

    @ViewBuilder
    private var confirmButton: some View {
        if case .result(_, let mode) = model.state {
            Button("Insert") {
                guard let composition = model.accept() else { return }
                onInsert(composition, mode)
                close()
            }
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
