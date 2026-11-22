import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// The sheets and alerts of the Drive column: new folder, move, delete for good, sharing, and what went wrong.
struct DriveDialogs: ViewModifier {
    let workspace: DriveWorkspace

    func body(content: Content) -> some View {
        content
            .sheet(item: promptSheet) { prompt in
                switch prompt {
                case .newFolder:
                    NewFolderSheet(workspace: workspace)
                case .move(let ids):
                    MoveSheet(workspace: workspace, ids: ids)
                case .deleteForGood:
                    EmptyView()
                }
            }
            .confirmationDialog(deleteTitle, isPresented: asksToDelete, titleVisibility: .visible) {
                Button("Delete for Good", role: .destructive) {
                    if case .deleteForGood(let ids, _)? = workspace.prompt { workspace.deleteForGood(ids) }
                    workspace.prompt = nil
                }
                .accessibilityIdentifier("drive.confirmDelete")
            } message: {
                Text("This cannot be undone. People it was shared with lose access.")
            }
            .sheet(isPresented: Binding(get: { workspace.sharing != nil }, set: { if !$0 { workspace.sharing = nil } })) {
                if let model = workspace.sharing {
                    SharingSheet(model: model) {
                        workspace.sharing = nil
                        workspace.reload()
                    }
                }
            }
            .alert(
                "The action failed", isPresented: Binding(get: { workspace.browser.lastError != nil }, set: { if !$0 { workspace.browser.clearError() } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: workspace.browser.lastError?.reason.message ?? "")
            }
            .alert("Could not open the file", isPresented: Binding(get: { workspace.notice != nil }, set: { if !$0 { workspace.notice = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: workspace.notice ?? "")
            }
    }

    /// Only the sheets of the prompt enum; the delete confirmation is a dialog.
    private var promptSheet: Binding<DriveWorkspace.Prompt?> {
        Binding(
            get: {
                switch workspace.prompt {
                case .newFolder?, .move?: workspace.prompt
                case .deleteForGood?, nil: nil
                }
            },
            set: { if $0 == nil { workspace.prompt = nil } })
    }

    private var asksToDelete: Binding<Bool> {
        Binding(
            get: { if case .deleteForGood? = workspace.prompt { true } else { false } },
            set: { if !$0, case .deleteForGood? = workspace.prompt { workspace.prompt = nil } })
    }

    private var deleteTitle: LocalizedStringKey {
        if case .deleteForGood(_, let label)? = workspace.prompt { "Delete “\(label)” for good?" } else { "Delete for good?" }
    }
}

private struct NewFolderSheet: View {
    let workspace: DriveWorkspace
    @State private var name = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Folder")
                .font(TMTypography.sectionTitle)
            TextField("Folder name", text: $name)
                .focused($focused)
                .onSubmit(create)
                .accessibilityIdentifier("drive.newFolder.name")
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("drive.newFolder.create")
            }
        }
        .padding(20)
        .frame(width: 320)
        .onAppear { focused = true }
    }

    private func create() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        workspace.createFolder(named: name)
        dismiss()
    }
}

/// "Move to…": the folders of My Files, with their path, and the top level.
private struct MoveSheet: View {
    let workspace: DriveWorkspace
    let ids: Set<String>
    @State private var targets: [Target]?
    @State private var chosen: String?
    @Environment(\.dismiss) private var dismiss

    struct Target: Identifiable, Hashable {
        var id: String?
        var path: String
    }

    private static let top = "top"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Move to…")
                .font(TMTypography.sectionTitle)
            if let targets {
                List(targets, selection: $chosen) { target in
                    Label(target.path, systemImage: target.id == nil ? "externaldrive" : "folder")
                        .tag(target.id ?? Self.top)
                }
                .frame(height: 220)
                .accessibilityIdentifier("drive.move.list")
            } else {
                LoadingStateView("Loading folders…")
                    .frame(height: 220)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Move") {
                    guard let chosen else { return }
                    workspace.move(ids, to: chosen == Self.top ? nil : chosen)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen == nil)
                .accessibilityIdentifier("drive.move.confirm")
            }
        }
        .padding(20)
        .frame(width: 380)
        .task {
            let folders = await workspace.browser.moveTargets(for: ids)
            guard let folders else {
                dismiss()
                return
            }
            let names = Dictionary(folders.map { ($0.id, $0) }) { first, _ in first }
            func path(_ folder: DriveFolder) -> String {
                var parts = [folder.name]
                var next = folder.parentId
                while let id = next, let parent = names[id] {
                    parts.insert(parent.name, at: 0)
                    next = parent.parentId
                }
                return parts.joined(separator: " / ")
            }
            targets = [Target(id: nil, path: String(localized: "My Files"))] + folders.map { Target(id: $0.id, path: path($0)) }
        }
    }
}
