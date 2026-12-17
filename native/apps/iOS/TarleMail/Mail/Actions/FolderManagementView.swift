import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// Create, rename and delete folders, and mark a folder as read (plans/02 I4.2). The edit buttons only show for a
/// mailbox where the user has full access; the others say why they are missing.
struct FolderManagementView: View {
    let model: MailboxListModel
    @Environment(\.dismiss) private var dismiss
    @Environment(ToastCenter.self) private var toasts
    @State private var prompt: Prompt?
    @State private var name = ""
    @State private var deleting: SidebarEntry?
    @State private var failureText: String?

    private enum Prompt: Identifiable {
        case create(owner: String, parent: SidebarEntry?)
        case rename(SidebarEntry)

        var id: String {
            switch self {
            case .create(let owner, let parent): "create-\(owner)-\(parent?.id ?? "")"
            case .rename(let entry): "rename-\(entry.id)"
            }
        }

        var title: LocalizedStringKey {
            switch self {
            case .create(_, let parent): parent == nil ? "New Folder" : "New Subfolder"
            case .rename: "Rename Folder"
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.groups) { group in
                    let canManage = model.canManageFolders(in: group.id)
                    Section {
                        ForEach(group.roleFolders) { entry in
                            row(entry, canManage: false)
                        }
                        ForEach(group.customFolders) { entry in
                            row(entry, canManage: canManage)
                        }
                        if canManage {
                            Button {
                                name = ""
                                prompt = .create(owner: group.id, parent: nil)
                            } label: {
                                Label("New Folder", systemImage: "folder.badge.plus")
                            }
                            .accessibilityIdentifier("new-folder-\(group.id)")
                        }
                    } header: {
                        Text(verbatim: group.name)
                    } footer: {
                        if !canManage {
                            Text("You do not have permission to change the folders of this mailbox.")
                        }
                    }
                }
            }
            .navigationTitle("Folders")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("folders-done")
                }
            }
            .alert(prompt?.title ?? "", isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } })) {
                TextField("Folder name", text: $name)
                    .accessibilityIdentifier("folder-name")
                Button("Cancel", role: .cancel) {}
                Button(saveTitle) { save() }
            }
            .confirmationDialog(
                "Delete this folder?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible, presenting: deleting
            ) { entry in
                Button("Delete Folder", role: .destructive) {
                    Task { await model.deleteFolder(entry.id) }
                }
            } message: { _ in
                Text("Its messages move to Trash.")
            }
            .onChange(of: model.folderFailure) { _, failure in failureText = failure?.userMessage }
            .alert(
                "Folder action failed", isPresented: Binding(get: { failureText != nil }, set: { if !$0 { failureText = nil } })
            ) {
                Button("OK") {}
            } message: {
                Text(verbatim: failureText ?? "")
            }
        }
    }

    private var saveTitle: LocalizedStringKey {
        if case .rename = prompt { "Rename" } else { "Create" }
    }

    @ViewBuilder
    private func row(_ entry: SidebarEntry, canManage: Bool) -> some View {
        HStack {
            Label {
                Text(verbatim: entry.title)
            } icon: {
                Image(systemName: entry.role == nil ? "folder" : "tray")
            }
            .padding(.leading, CGFloat(entry.depth) * 16)
            Spacer()
            if let count = entry.count, case .unread(let unread) = count, unread > 0 {
                Text(unread, format: .number)
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("folder-\(entry.id)")
        .swipeActions(edge: .trailing) {
            if canManage {
                Button("Delete", role: .destructive) { deleting = entry }
                Button("Rename") {
                    name = entry.title
                    prompt = .rename(entry)
                }
                .tint(.orange)
            }
        }
        .swipeActions(edge: .leading) {
            markRead(entry)
        }
        .contextMenu {
            markRead(entry)
            if canManage {
                Button {
                    name = ""
                    prompt = .create(owner: MailboxRef.owner(of: entry.id), parent: entry)
                } label: {
                    Label("New Subfolder", systemImage: "folder.badge.plus")
                }
                Button {
                    name = entry.title
                    prompt = .rename(entry)
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    deleting = entry
                } label: {
                    Label("Delete Folder", systemImage: "trash")
                }
            }
        }
    }

    private func markRead(_ entry: SidebarEntry) -> some View {
        Button {
            Task {
                if await model.markAllRead(in: entry.id) {
                    toasts.show(Toast(message: String(localized: "All messages marked as read")))
                }
            }
        } label: {
            Label("Mark All as Read", systemImage: "envelope.open")
        }
        .tint(TMColor.accent)
        .accessibilityIdentifier("folder-mark-read-\(entry.id)")
    }

    private func save() {
        guard let prompt else { return }
        let text = name
        Task {
            switch prompt {
            case .create(let owner, let parent):
                await model.createFolder(name: text, parent: parent?.id, in: owner)
            case .rename(let entry):
                await model.renameFolder(entry.id, to: text)
            }
        }
    }
}
