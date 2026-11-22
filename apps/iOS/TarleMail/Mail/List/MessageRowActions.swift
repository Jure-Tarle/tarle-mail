import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// What can be done to a row. Swipe, context menu and VoiceOver actions all read from here, so a gesture always has
/// a visible and an accessible twin (plans/03 section 5, rule 8).
private enum RowAction: CaseIterable {
    case archive, toggleRead, toggleFlag, markSpam, delete

    func title(for row: MessageRow) -> LocalizedStringKey {
        switch self {
        case .archive: "Archive"
        case .toggleRead: row.isUnread ? "Mark as Read" : "Mark as Unread"
        case .toggleFlag: row.isFlagged ? "Remove Flag" : "Flag"
        case .markSpam: "Move to Spam"
        case .delete: "Delete"
        }
    }

    func systemImage(for row: MessageRow) -> String {
        switch self {
        case .archive: "archivebox"
        case .toggleRead: row.isUnread ? "envelope.open" : "envelope.badge"
        case .toggleFlag: row.isFlagged ? "flag.slash" : "flag"
        case .markSpam: "xmark.bin"
        case .delete: "trash"
        }
    }

    func mailAction(for row: MessageRow) -> MailAction {
        switch self {
        case .archive: .archive
        case .toggleRead: .setRead(row.isUnread)
        case .toggleFlag: .setFlagged(!row.isFlagged)
        case .markSpam: .markSpam
        case .delete: .delete
        }
    }

    var identifier: String {
        switch self {
        case .archive: "archive"
        case .toggleRead: "read"
        case .toggleFlag: "flag"
        case .markSpam: "spam"
        case .delete: "delete"
        }
    }
}

/// Swipe actions (right: archive, left: read and delete), a context menu with a preview, and the same actions for
/// VoiceOver. An action the user's right does not allow is left out of the swipes and disabled in the menu.
struct MessageRowActions: ViewModifier {
    let model: MessageListModel
    let row: MessageRow
    @Environment(ToastCenter.self) private var toasts
    @State private var confirmsPermanentDelete = false

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                swipeButton(.archive)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                swipeButton(.toggleRead)
                swipeButton(.toggleFlag)
                swipeButton(.delete)
            }
            .contextMenu {
                ForEach(RowAction.allCases, id: \.self) { action in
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
                ForEach(RowAction.allCases.filter(isAvailable), id: \.self) { action in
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

    @ViewBuilder
    private func swipeButton(_ action: RowAction) -> some View {
        if isAvailable(action) {
            Button(role: action == .delete ? .destructive : nil) {
                run(action)
            } label: {
                Label(action.title(for: row), systemImage: action.systemImage(for: row))
            }
            .tint(Self.tint(action))
            .accessibilityIdentifier("swipe-\(action.identifier)")
        }
    }

    private func isAvailable(_ action: RowAction) -> Bool {
        model.availability(of: action.mailAction(for: row), ids: [row.id]).isEnabled
    }

    private func run(_ action: RowAction) {
        if action == .delete, model.deleteIsPermanent(ids: [row.id]) {
            confirmsPermanentDelete = true
        } else {
            Task { await MailActionRunner.run(action.mailAction(for: row), ids: [row.id], model: model, toasts: toasts) }
        }
    }

    private static func tint(_ action: RowAction) -> Color {
        switch action {
        case .archive: .green
        case .toggleRead: TMColor.accent
        case .toggleFlag: .orange
        case .markSpam, .delete: TMColor.danger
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
