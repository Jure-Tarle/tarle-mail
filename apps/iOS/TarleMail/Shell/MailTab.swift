import SwiftUI
import TMDesign
import TMFeatures

/// The Mail tab: a navigation stack on the iPhone (mailboxes, list, conversation), three columns on the iPad.
/// Both read and write the selection in `AppRouter`, so a deep link or a restored state works on either.
struct MailTab: View {
    let session: AccountSession
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var mailboxes: MailboxListModel
    /// False until the tab has been laid out once: a conversation that is on the path at launch (deep link, restored
    /// state) is pushed after that, so the tab bar is hidden by a push and not by the first build of the stack.
    @State private var isStackLive = false

    init(session: AccountSession) {
        self.session = session
        _mailboxes = State(initialValue: MailboxListModel(session: session))
    }

    var body: some View {
        if sizeClass == .compact {
            stack
        } else {
            split
        }
    }

    private var stack: some View {
        @Bindable var router = router
        return NavigationStack(
            path: Binding(
                get: { isStackLive ? router.phonePath : [] },
                set: { if isStackLive { router.phonePath = $0 } })
        ) {
            MailboxListView(model: mailboxes, style: .push)
                .task {
                    try? await Task.sleep(for: .milliseconds(400))
                    isStackLive = true
                }
                .navigationDestination(for: MailRoute.self) { route in
                    switch route {
                    case .list(let selection):
                        MessageListView(session: session, selection: selection, style: .push)
                    case .message(let id):
                        ConversationView(session: session, emailID: id)
                            .id(id)
                    }
                }
        }
    }

    private var split: some View {
        @Bindable var router = router
        return NavigationSplitView {
            MailboxListView(model: mailboxes, style: .select)
        } content: {
            if let selection = router.selection {
                MessageListView(session: session, selection: selection, style: .select)
                    .id(selection)
            } else {
                EmptyStateView(title: "No mailbox selected", systemImage: "tray", message: "Choose a mailbox.")
            }
        } detail: {
            if let id = router.emailID {
                NavigationStack {
                    ConversationView(session: session, emailID: id)
                }
                .id(id)
            } else {
                EmptyStateView(title: "No message selected", systemImage: "envelope.open", message: "Choose a message to read it.")
            }
        }
        .onAppear { router.selectDefaultMailbox() }
    }
}

/// Whether a row pushes a destination (iPhone) or sets the selection (iPad).
enum MailRowStyle {
    case push
    case select
}
