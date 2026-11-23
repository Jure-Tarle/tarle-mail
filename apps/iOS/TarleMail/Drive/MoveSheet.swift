import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// Where to move items: the user's own folders as a tree, with My Files at the top (plans/02 I8.2). The folders the
/// items themselves hold are not offered; the model leaves them out.
struct MoveSheet: View {
    let browser: DriveBrowserModel
    let ids: Set<String>
    let onMove: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var targets: [DriveFolder]?
    @State private var chosen: String?
    @State private var hasChosen = false

    private struct Node: Identifiable {
        var folder: DriveFolder
        var depth: Int
        var id: String { folder.id }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let targets {
                    tree(targets)
                } else if let error = browser.lastError {
                    ErrorStateView(message: error.reason.message) { Task { await load() } }
                } else {
                    LoadingStateView("Loading folders…")
                }
            }
            .navigationTitle("Move to…")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Move") {
                        onMove(chosen)
                        dismiss()
                    }
                    .disabled(!hasChosen)
                    .accessibilityIdentifier("drive-move-confirm")
                }
            }
        }
        .task { await load() }
        .accessibilityIdentifier("drive-move-sheet")
    }

    private func load() async {
        browser.clearError()
        targets = await browser.moveTargets(for: ids)
    }

    private func tree(_ folders: [DriveFolder]) -> some View {
        List {
            choice(id: nil, name: String(localized: "My Files"), depth: 0, symbol: "externaldrive")
            ForEach(nodes(of: folders)) { node in
                choice(id: node.id, name: node.folder.name, depth: node.depth + 1, symbol: "folder")
            }
        }
        .listStyle(.plain)
    }

    private func choice(id: String?, name: String, depth: Int, symbol: String) -> some View {
        Button {
            chosen = id
            hasChosen = true
        } label: {
            HStack {
                Image(systemName: symbol)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text(verbatim: name)
                    .foregroundStyle(TMColor.primaryLabel)
                Spacer()
                if hasChosen, chosen == id {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, CGFloat(depth) * 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(hasChosen && chosen == id ? .isSelected : [])
        .accessibilityIdentifier("drive-move-target-\(id ?? "root")")
    }

    /// The folders in tree order: each folder below its parent, siblings by name. A folder whose parent is not in the
    /// list (it is inside what the items hold, or not the user's) starts at the top.
    private func nodes(of folders: [DriveFolder]) -> [Node] {
        let known = Set(folders.map(\.id))
        let children = Dictionary(grouping: folders) { $0.parentId.flatMap { known.contains($0) ? $0 : nil } }
        func walk(_ parent: String?, depth: Int) -> [Node] {
            (children[parent] ?? []).flatMap { [Node(folder: $0, depth: depth)] + walk($0.id, depth: depth + 1) }
        }
        return walk(nil, depth: 0)
    }
}
