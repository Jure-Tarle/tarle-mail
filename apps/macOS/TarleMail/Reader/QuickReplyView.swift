import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// The one-line reply under the message (plans/01 M3.4): a field that grows while typing, sends through the same
/// composer model and outbox as the composer window, and opens the window when more room is wanted.
struct QuickReplyView: View {
    let reader: ReaderModel
    let detail: EmailDetail
    @Environment(\.openWindow) private var openWindow
    @State private var text = ""
    @State private var composer: ComposerModel?
    @State private var preparation: Task<Void, Never>?
    @State private var failure: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "arrowshape.turn.up.left")
                    .foregroundStyle(TMColor.secondaryLabel)
                    .padding(.top, 3)
                    .accessibilityHidden(true)
                TextField(placeholder, text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .focused($isFocused)
                    .disabled(isLocked)
                    .onChange(of: text) { _, _ in prepareIfNeeded() }
                    .accessibilityLabel("Quick reply")
                    .accessibilityIdentifier("quickReply.field")
            }
            if let failure {
                Text(verbatim: failure)
                    .font(.footnote)
                    .foregroundStyle(TMColor.danger)
            }
            if let composer, isSending {
                SendStatusBar(model: composer)
            }
            if !text.isEmpty, !isSending {
                HStack {
                    Spacer()
                    Button("Open in Window") { expand() }
                        .accessibilityIdentifier("quickReply.expand")
                    Button("Send") { send() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!canSend)
                        .help(canSend ? Text("Send the reply") : Text(verbatim: sendHelp))
                        .accessibilityIdentifier("quickReply.send")
                }
                .controlSize(.small)
            }
        }
        .padding(.top, 4)
        .onChange(of: detail.id) { _, _ in reset() }
        .onChange(of: composer?.sendState) { old, state in
            if state == .sent {
                reset()
            } else if state == .editing, case .sending? = old {
                // Undo: the model has the text in its body already, so it starts over with a fresh one.
                composer?.close()
                composer = nil
                prepareIfNeeded()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quickReply")
    }

    private var placeholder: LocalizedStringKey {
        "Reply to \(detail.summary.from.first?.displayName ?? String(localized: "sender"))…"
    }

    private var isSending: Bool {
        guard let state = composer?.sendState else { return false }
        return state != .editing
    }

    private var isLocked: Bool { isSending }

    private var canSend: Bool {
        guard let composer else { return false }
        return composer.canSend && !text.allSatisfy(\.isWhitespace)
    }

    private var sendHelp: String {
        guard let composer else { return String(localized: "Preparing the reply…") }
        return ComposerIssueText.explanation(for: composer.issues) ?? ""
    }

    /// The reply model starts with the first key, so a click alone costs nothing.
    private func prepareIfNeeded() {
        guard composer == nil, preparation == nil, !text.isEmpty else { return }
        let reader = reader
        preparation = Task {
            do {
                let complete = try await reader.completeDetail()
                let model = ComposerModel(session: reader.session, mode: .reply(complete))
                await model.prepare()
                composer = model
            } catch {
                failure = LoadFailure(error).message
            }
            preparation = nil
        }
    }

    private func send() {
        guard let composer else { return }
        SeededBody.apply(text, to: composer)
        Task { await composer.send() }
    }

    private func expand() {
        openWindow(value: ComposeRequest.answering(
            .reply, emailID: detail.id, accountID: reader.session.id.rawValue, seedText: text))
        reset()
    }

    private func reset() {
        preparation?.cancel()
        preparation = nil
        composer?.close()
        composer = nil
        text = ""
        failure = nil
    }
}
