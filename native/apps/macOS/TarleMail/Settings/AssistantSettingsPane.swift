import SwiftUI
import TMFeatures

/// Settings › Assistant: the assistant of one mailbox and its automatic reply drafts (plans/06 M10).
struct AssistantSettingsPane: View {
    let session: AccountSession

    var body: some View {
        MailboxPane(session: session) { mailbox in
            AssistantSettingsEditor(session: session, mailbox: mailbox)
        }
        .accessibilityIdentifier("settings.assistant")
    }
}

private struct AssistantSettingsEditor: View {
    @State private var model: AgentSettingsModel

    init(session: AccountSession, mailbox: MailboxInfo) {
        _model = State(initialValue: AgentSettingsModel(api: session.services.api.agent, mailboxID: mailbox.id))
    }

    var body: some View {
        // Opening a draft from here would need the mail window; the settings show the state only.
        AssistantSettingsForm(model: model) { _ in }
    }
}
