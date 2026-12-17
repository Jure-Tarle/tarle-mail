import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// What can be done to a row. Swipe, context menu and VoiceOver actions all read from here, so a gesture always has
/// a visible and an accessible twin (plans/03 section 5, rule 8).
private enum RowAction: CaseIterable {
    case archive, toggleRead, toggleFlag, snooze, unsnooze, markSpam, delete, replyWithAI

    /// The action a swipe slot of the preferences stands for.
    init?(_ choice: LocalPreferences.SwipeChoice) {
        switch choice {
        case .none: return nil
        case .archive: self = .archive
        case .toggleRead: self = .toggleRead
        case .toggleFlag: self = .toggleFlag
        case .snooze: self = .snooze
        case .markSpam: self = .markSpam
        case .delete: self = .delete
        case .replyWithAI: self = .replyWithAI
        }
    }

    func title(for row: MessageRow) -> LocalizedStringKey {
        switch self {
        case .archive: "Archive"
        case .toggleRead: row.isUnread ? "Mark as Read" : "Mark as Unread"
        case .toggleFlag: row.isFlagged ? "Remove Flag" : "Flag"
        case .snooze: "Snooze"
        case .unsnooze: "Unsnooze"
        case .markSpam: "Move to Spam"
        case .delete: "Delete"
        case .replyWithAI: "Reply with AI"
        }
    }

    /// The short label under a swipe button, as Mail has it. The full title (``title(for:)``) stays for VoiceOver and
    /// the menu: in German "Als gelesen markieren" made the button so wide that three of them covered the row, and the
    /// swipe stopped at the edge of a long swipe.
    func swipeTitle(for row: MessageRow) -> LocalizedStringKey {
        switch self {
        case .archive: "Archive"
        case .toggleRead: row.isUnread ? "Read" : "Unread"
        case .toggleFlag: row.isFlagged ? "Unflag" : "Flag"
        case .snooze: "Snooze"
        case .unsnooze: "Unsnooze"
        case .markSpam: "Spam"
        case .delete: "Delete"
        case .replyWithAI: "AI Reply"
        }
    }

    func systemImage(for row: MessageRow) -> String {
        switch self {
        case .archive: "archivebox"
        case .toggleRead: row.isUnread ? "envelope.open" : "envelope.badge"
        case .toggleFlag: row.isFlagged ? "flag.slash" : "flag"
        case .snooze, .unsnooze: "moon.zzz"
        case .markSpam: "xmark.bin"
        case .delete: "trash"
        case .replyWithAI: "sparkles"
        }
    }

    /// The cache action behind it; snooze comes from the Tarle Mail extras and is not a mail action.
    func mailAction(for row: MessageRow) -> MailAction? {
        switch self {
        case .archive: .archive
        case .toggleRead: .setRead(row.isUnread)
        case .toggleFlag: .setFlagged(!row.isFlagged)
        case .markSpam: .markSpam
        case .delete: .delete
        case .snooze, .unsnooze, .replyWithAI: nil
        }
    }

    var identifier: String {
        switch self {
        case .archive: "archive"
        case .toggleRead: "read"
        case .toggleFlag: "flag"
        case .snooze: "snooze"
        case .unsnooze: "unsnooze"
        case .markSpam: "spam"
        case .delete: "delete"
        case .replyWithAI: "ai-reply"
        }
    }
}

/// Swipe actions (as set in the settings; right: archive and snooze, left: read, flag and delete by default), a
/// context menu with a preview, and the same actions for VoiceOver. An action the user's right does not allow is
/// left out of the swipes and disabled in the menu. In the Snoozed list the only action is Unsnooze.
struct MessageRowActions: ViewModifier {
    let model: MessageListModel
    let row: MessageRow
    /// Opens the snooze sheet for the row.
    let onSnooze: (MessageRow) -> Void
    /// Opens a reply that starts in "Write with AI".
    let onReplyWithAI: (MessageRow) -> Void
    @Environment(ToastCenter.self) private var toasts
    @Environment(LocalPreferences.self) private var preferences
    @State private var confirmsPermanentDelete = false

    private var isSnoozedList: Bool { model.selection == .snoozed }
    private var hasExtras: Bool { model.session.features.extras }
    private var offersAIReply: Bool { model.session.features.agent && !isSnoozedList }
    /// Unless the settings put "Reply with AI" in a swipe slot (a long swipe then runs it), it sits last on the leading
    /// swipe, so a long swipe keeps doing what the settings say.
    /// With one action per side nothing is added: each side does exactly what the settings say.
    private var addsAIReplyToLeadingSwipe: Bool {
        offersAIReply && preferences.swipeLayout == .several
            && !preferences.leadingSwipes.contains(.replyWithAI) && !preferences.trailingSwipes.contains(.replyWithAI)
    }

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                ForEach(swipes(preferences.activeLeadingSwipes, unsnoozes: true), id: \.self) { swipeButton($0) }
                if addsAIReplyToLeadingSwipe { aiReplyButton.tint(.purple) }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                ForEach(swipes(preferences.activeTrailingSwipes, unsnoozes: false), id: \.self) { swipeButton($0) }
            }
            .contextMenu {
                if offersAIReply { aiReplyButton }
                ForEach(menuActions, id: \.self) { action in
                    Button(role: action == .delete ? .destructive : nil) {
                        run(action)
                    } label: {
                        Label(action.title(for: row), systemImage: action.systemImage(for: row))
                    }
                    .disabled(!isAvailable(action))
                    .accessibilityIdentifier("menu-\(action.identifier)")
                }
            } preview: {
                RowPreview(email: row.email)
            }
            .accessibilityActions {
                if offersAIReply { Button("Reply with AI") { onReplyWithAI(row) } }
                ForEach(menuActions.filter(isAvailable), id: \.self) { action in
                    Button(action.title(for: row)) { run(action) }
                }
            }
            .confirmationDialog("Delete permanently?", isPresented: $confirmsPermanentDelete, titleVisibility: .visible) {
                Button("Delete Permanently", role: .destructive) {
                    Task { await MailActionRunner.run(.delete, ids: [row.id], model: model, toasts: toasts) }
                }
            } message: {
                Text("This message cannot be restored.")
            }
    }

    /// The actions of the swipe slots that apply to this row, each once. The Snoozed list swipes right to unsnooze.
    private func swipes(_ choices: [LocalPreferences.SwipeChoice], unsnoozes: Bool) -> [RowAction] {
        if isSnoozedList { return unsnoozes && isAvailable(.unsnooze) ? [.unsnooze] : [] }
        var result: [RowAction] = []
        for action in choices.compactMap(RowAction.init) where isAvailable(action) && !result.contains(action) {
            result.append(action)
        }
        return result
    }

    private var menuActions: [RowAction] {
        isSnoozedList ? [.unsnooze] : RowAction.allCases.filter { $0 != .unsnooze && $0 != .replyWithAI && ($0 != .snooze || hasExtras) }
    }

    @ViewBuilder
    private func swipeButton(_ action: RowAction) -> some View {
        Button(role: action == .delete ? .destructive : nil) {
            run(action)
        } label: {
            Label(action.swipeTitle(for: row), systemImage: action.systemImage(for: row))
        }
        .accessibilityLabel(Text(action.title(for: row)))
        .tint(Self.tint(action))
        .accessibilityIdentifier("swipe-\(action.identifier)")
    }

    private var aiReplyButton: some View {
        Button {
            onReplyWithAI(row)
        } label: {
            Label("AI Reply", systemImage: "sparkles")
        }
        .accessibilityLabel(Text("Reply with AI"))
        .accessibilityIdentifier("swipe-ai-reply")
    }

    private func isAvailable(_ action: RowAction) -> Bool {
        switch action {
        case .snooze: hasExtras && !row.isServerBacked && row.capabilities.canMove
        case .unsnooze: hasExtras && isSnoozedList
        case .replyWithAI: offersAIReply
        default: action.mailAction(for: row).map { model.availability(of: $0, ids: [row.id]).isEnabled } ?? false
        }
    }

    private func run(_ action: RowAction) {
        switch action {
        case .snooze:
            onSnooze(row)
        case .replyWithAI:
            onReplyWithAI(row)
        case .unsnooze:
            Task {
                await SnoozeRunner.unsnooze([row.id], session: model.session, toasts: toasts)
                await model.reload()
            }
        default:
            guard let mailAction = action.mailAction(for: row) else { return }
            if action == .delete, model.deleteIsPermanent(ids: [row.id]) {
                confirmsPermanentDelete = true
            } else {
                Task { await MailActionRunner.run(mailAction, ids: [row.id], model: model, toasts: toasts) }
            }
        }
    }

    private static func tint(_ action: RowAction) -> Color {
        switch action {
        case .archive: .green
        case .toggleRead: TMColor.accent
        case .toggleFlag: .orange
        case .snooze, .unsnooze: .indigo
        case .markSpam, .delete: TMColor.danger
        case .replyWithAI: .purple
        }
    }
}

/// The preview of the context menu: the message as the list shows it, larger.
private struct RowPreview: View {
    let email: EmailSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: email.from.first?.name ?? email.from.first?.email ?? "")
                .font(.headline)
            Text(verbatim: email.subject ?? "")
                .font(.subheadline.weight(.semibold))
            Text(verbatim: email.preview)
                .font(.subheadline)
                .foregroundStyle(TMColor.secondaryLabel)
        }
        .padding()
        .frame(width: 320, alignment: .leading)
    }
}
