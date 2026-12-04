import Observation
import SwiftUI
import TMFeatures
import TMModel

/// The actions behind the hardware keyboard shortcuts (plans/02 I11.1), with the shortcuts of the Mac app (plans/01
/// section 2). The scene publishes them as a focused value, the commands in the menu bar and the overlay that shows on
/// the iPad when ⌘ is held down read them. An action that needs an open message is nil without one, which greys the
/// menu item out.
struct MailShortcuts {
    var newMessage: () -> Void
    var search: () -> Void
    var refresh: () -> Void
    var reply: (() -> Void)?
    var replyAll: (() -> Void)?
    var forward: (() -> Void)?
    var archive: (() -> Void)?
    var delete: (() -> Void)?
    var markSpam: (() -> Void)?
    var toggleRead: (() -> Void)?
    var toggleFlag: (() -> Void)?
    var nextMessage: (() -> Void)?
    var previousMessage: (() -> Void)?
}

extension FocusedValues {
    @Entry var mailShortcuts: MailShortcuts?
}

/// The menus of the app on a hardware keyboard: File (new message), Edit (find), Mailbox and Message. The letters are the
/// Mac's: ⌘N, ⌘R, ⇧⌘R, ⇧⌘F, ⌃⌘A, ⌘⌫, ⇧⌘J, ⇧⌘L, ⇧⌘U and ⇧⌘N for getting mail (⌘R is reply, as in Mail).
struct MailCommands: Commands {
    @FocusedValue(\.mailShortcuts) private var shortcuts

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Message") { shortcuts?.newMessage() }
                .keyboardShortcut("n")
                .disabled(shortcuts == nil)
        }
        CommandGroup(after: .textEditing) {
            Button("Search") { shortcuts?.search() }
                .keyboardShortcut("f")
                .disabled(shortcuts == nil)
        }
        CommandMenu("Mailbox") {
            Button("Get New Mail") { shortcuts?.refresh() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(shortcuts == nil)
        }
        CommandMenu("Message") {
            Button("Reply") { shortcuts?.reply?() }
                .keyboardShortcut("r")
                .disabled(shortcuts?.reply == nil)
            Button("Reply All") { shortcuts?.replyAll?() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(shortcuts?.replyAll == nil)
            Button("Forward") { shortcuts?.forward?() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(shortcuts?.forward == nil)
            Divider()
            Button("Archive") { shortcuts?.archive?() }
                .keyboardShortcut("a", modifiers: [.command, .control])
                .disabled(shortcuts?.archive == nil)
            Button("Delete") { shortcuts?.delete?() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(shortcuts?.delete == nil)
            Button("Move to Spam") { shortcuts?.markSpam?() }
                .keyboardShortcut("j", modifiers: [.command, .shift])
                .disabled(shortcuts?.markSpam == nil)
            Divider()
            Button("Mark as Read or Unread") { shortcuts?.toggleRead?() }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(shortcuts?.toggleRead == nil)
            Button("Flag or Unflag") { shortcuts?.toggleFlag?() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(shortcuts?.toggleFlag == nil)
            Divider()
            Button("Next Message") { shortcuts?.nextMessage?() }
                .keyboardShortcut("]")
                .disabled(shortcuts?.nextMessage == nil)
            Button("Previous Message") { shortcuts?.previousMessage?() }
                .keyboardShortcut("[")
                .disabled(shortcuts?.previousMessage == nil)
        }
    }
}

/// Runs the shortcuts on the message the scene has open. It reads the conversation of `AppRouter.emailID` with its own
/// `ConversationModel`, the model of the reader: the same rules for who may archive, delete or flag, the same outbox
/// calls, and the same result, the reader's own model notices the change through the session.
@MainActor
@Observable
final class KeyboardActions {
    /// Deleting from the trash or drafts waits for the user to confirm.
    private(set) var pendingDelete: ConversationModel?

    func compose(
        _ make: @escaping (String) -> ComposeRequest.Kind, session: AccountSession, router: AppRouter, composer: ComposeCoordinator,
        writesWithAI: Bool = false, aiInstruction: String? = nil
    ) {
        guard let id = router.emailID else { return }
        Task {
            let model = ConversationModel(session: session, emailID: id)
            await model.load()
            guard let opened = model.opened else { return }
            composer.open(make(opened.id), in: session, writesWithAI: writesWithAI, aiInstruction: aiInstruction)
        }
    }

    func perform(_ action: ConversationModel.Action, session: AccountSession, router: AppRouter, toasts: ToastCenter) {
        guard let id = router.emailID else { return }
        Task {
            let model = ConversationModel(session: session, emailID: id)
            await model.load()
            if action == .delete, model.messages.contains(where: Self.isInTrashOrDrafts) {
                pendingDelete = model
                return
            }
            await run(action, on: model, router: router, toasts: toasts)
        }
    }

    func confirmDelete(router: AppRouter, toasts: ToastCenter) {
        guard let model = pendingDelete else { return }
        pendingDelete = nil
        Task { await run(.delete, on: model, router: router, toasts: toasts) }
    }

    func cancelDelete() {
        pendingDelete = nil
    }

    func move(by offset: Int, router: AppRouter) {
        guard let id = router.emailID, let index = router.siblingIDs.firstIndex(of: id) else { return }
        let target = index + offset
        if router.siblingIDs.indices.contains(target) { router.emailID = router.siblingIDs[target] }
    }

    func canMove(by offset: Int, router: AppRouter) -> Bool {
        guard let id = router.emailID, let index = router.siblingIDs.firstIndex(of: id) else { return false }
        return router.siblingIDs.indices.contains(index + offset)
    }

    private func run(_ action: ConversationModel.Action, on model: ConversationModel, router: AppRouter, toasts: ToastCenter) async {
        if await model.perform(action), router.emailID == model.emailID { router.emailID = nil }
        if let failure = model.actionFailure { toasts.show(Toast(message: failure.userMessage)) }
    }

    private static func isInTrashOrDrafts(_ email: EmailSummary) -> Bool {
        email.mailboxIds.contains { id in
            if case .role(_, let role)? = MailboxRef(encoded: id) { return role == .trash || role == .drafts }
            return false
        }
    }
}
