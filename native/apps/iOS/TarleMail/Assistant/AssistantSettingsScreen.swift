import SwiftUI
import TMFeatures

/// Settings › Mailboxes › Assistant: the assistant of one mailbox and its automatic reply drafts.
struct AssistantSettingsScreen: View {
    let session: AccountSession
    let mailbox: MailboxInfo
    @Environment(AppRouter.self) private var router
    @State private var model: AgentSettingsModel

    init(session: AccountSession, mailbox: MailboxInfo) {
        self.session = session
        self.mailbox = mailbox
        _model = State(initialValue: AgentSettingsModel(api: session.services.api.agent, mailboxID: mailbox.id))
    }

    var body: some View {
        AssistantSettingsForm(model: model) { link in
            guard case .draft(let id) = link else { return }
            router.isSettingsPresented = false
            router.tab = .mail
            router.selection = .drafts
            router.emailID = id
        }
        .navigationTitle(mailbox.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
