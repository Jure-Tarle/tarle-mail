import SwiftUI
import TMDesign
import TMFeatures

/// One message in a window of its own (Message > Open in New Window, double-click on a row). The window holds the
/// reader of the message with its conversation, and Reply, Reply All and Forward in the toolbar. The system restores
/// it after a restart through the value of the `WindowGroup`.
struct MessageWindow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    let request: MessageWindowRequest
    @State private var model: MailWindowModel?
    @FocusState private var focus: MailColumn?

    var body: some View {
        content
            .frame(minWidth: 560, minHeight: 420)
            .task {
                await app.restore()
                guard model == nil else { return }
                guard let session = Self.session(for: request, in: app.environment) else { return }
                let window = MailWindowModel(environment: app.environment)
                window.attachMessage(request.emailID, to: session)
                model = window
            }
    }

    /// The session of the message's account; nil once the account signed out.
    static func session(for request: MessageWindowRequest, in environment: AppEnvironment) -> AccountSession? {
        environment.sessions.first { $0.id.rawValue == request.accountID }
    }

    @ViewBuilder
    private var content: some View {
        // The sessions are observed: a window of an account that signs out stops showing its mail.
        if app.didRestore, Self.session(for: request, in: app.environment) == nil {
            ErrorStateView(message: String(localized: "The account of this message is not signed in."))
                .accessibilityIdentifier("message.window.signedOut")
        } else if let model {
            ReaderColumn(model: model, focus: $focus)
                .navigationTitle(title(of: model))
                .toolbar { toolbar(model) }
                .focusedSceneValue(model)
                .overlay(alignment: .bottom) { WindowNoticeBanner(model: model) }
                .sheet(item: Bindable(model).original) { original in
                    OriginalMessageSheet(model: model, original: original)
                }
                .accessibilityIdentifier("message.window")
        } else {
            LoadingStateView("Loading message…")
        }
    }

    private func title(of model: MailWindowModel) -> String {
        let subject = model.reader?.detail?.summary.subject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return subject.isEmpty ? String(localized: "Message") : subject
    }

    private var context: CommandContext {
        CommandContext(
            openCompose: { openWindow(value: $0) }, openSettings: {}, openMessage: { openWindow(value: $0) },
            chooseFolder: { AttachmentFolderPicker.choose() })
    }

    @ToolbarContentBuilder
    private func toolbar(_ model: MailWindowModel) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            button("Reply", "arrowshape.turn.up.left", .reply, model, id: "message.reply")
            button("Reply All", "arrowshape.turn.up.left.2", .replyAll, model, id: "message.replyAll")
            button("Forward", "arrowshape.turn.up.right", .forward, model, id: "message.forward")
        }
    }

    private func button(
        _ title: LocalizedStringKey, _ symbol: String, _ command: MailCommand, _ model: MailWindowModel, id: String
    ) -> some View {
        Button(title, systemImage: symbol) { model.run(command, in: context) }
            .disabled(!model.isEnabled(command))
            .help(Text(title))
            .accessibilityIdentifier(id)
    }
}
