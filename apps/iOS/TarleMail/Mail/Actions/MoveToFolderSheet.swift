import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// "Move to…": the folder tree of the Tarle Mail mailbox the selected messages are in. Messages cannot move to
/// another Tarle Mail mailbox, so only that mailbox's folders are offered.
struct MoveToFolderSheet: View {
    let session: AccountSession
    let model: MessageListModel
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var folders: MailboxListModel

    init(session: AccountSession, model: MessageListModel, onPick: @escaping (String) -> Void) {
        self.session = session
        self.model = model
        self.onPick = onPick
        _folders = State(initialValue: MailboxListModel(session: session))
    }

    private var owner: String? {
        model.rows.first { model.selectedIDs.contains($0.id) }?.mailboxId.map(MailboxRef.owner(of:))
    }

    private var group: MailboxGroup? {
        folders.groups.first { $0.id == owner }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let group {
                    List {
                        Section {
                            ForEach(group.roleFolders + group.customFolders) { entry in
                                if case .mailbox(let id) = entry.selection, entry.role != .drafts {
                                    Button {
                                        dismiss()
                                        onPick(id)
                                    } label: {
                                        Label {
                                            Text(verbatim: entry.title)
                                        } icon: {
                                            Image(systemName: Self.symbol(for: entry.role))
                                        }
                                        .padding(.leading, CGFloat(entry.depth) * 16)
                                    }
                                    .disabled(!model.availability(of: .move(to: id)).isEnabled)
                                    .accessibilityIdentifier("move-target-\(id)")
                                }
                            }
                        } header: {
                            Text(verbatim: group.name)
                        }
                    }
                } else {
                    LoadingStateView("Loading mailboxes…")
                }
            }
            .navigationTitle("Move to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task { await folders.start() }
        }
        .presentationDetents([.medium, .large])
    }

    private static func symbol(for role: SystemRole?) -> String {
        switch role {
        case .inbox: "tray"
        case .drafts: "doc"
        case .sent: "paperplane"
        case .archive: "archivebox"
        case .junk: "xmark.bin"
        case .trash: "trash"
        case nil: "folder"
        }
    }
}
