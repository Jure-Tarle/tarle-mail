import SwiftUI
import TMFeatures
import TMServerAPI

/// The table of the open place: Name, Modified, Size, Owner, Sharing (plans/01 M8.1). Sorting goes through the
/// browser model; the rows are dragged out to the Finder (file promise) and onto folders and the path bar (move).
struct DriveTable: View {
    let workspace: DriveWorkspace
    var focus: FocusState<MailColumn?>.Binding

    var body: some View {
        @Bindable var browser = workspace.browser
        Table(of: DriveRow.self, selection: $browser.selectedIDs, sortOrder: sortOrder) {
            TableColumn("Name", value: \.entry.name) { row in
                DriveNameCell(workspace: workspace, row: row)
            }
            .width(min: 160, ideal: 260)
            TableColumn("Modified", value: \.entry.updatedAt) { row in
                Text(row.entry.updatedAt, format: .dateTime.day().month(.abbreviated).year().hour().minute())
                    .foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 130)
            TableColumn("Size", value: \.entry.size) { row in
                Text(row.isFolder ? "—" : row.entry.size.fileSizeText)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 60, ideal: 80)
            TableColumn("Owner", value: \.entry.ownerName) { row in
                Text(verbatim: row.entry.ownerName)
                    .foregroundStyle(.secondary)
            }
            .width(min: 70, ideal: 100)
            TableColumn("Sharing") { row in
                if let sharing = row.entry.sharingText {
                    Label {
                        Text(sharing)
                    } icon: {
                        Image(systemName: row.entry.linkToken != nil ? "link" : "person.2")
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .width(min: 70, ideal: 100)
        } rows: {
            ForEach(browser.rows) { row in
                if row.isFolder, !row.isTrashed, workspace.view == .my {
                    TableRow(row)
                        .draggable(workspace.dragItem(for: row))
                        .dropDestination(for: DriveDragItem.self) { items in
                            move(items, into: row)
                        }
                } else {
                    TableRow(row)
                        .draggable(workspace.dragItem(for: row))
                }
            }
        }
        .contextMenu(forSelectionType: DriveRow.ID.self) { ids in
            DriveMenu(workspace: workspace, ids: ids)
        } primaryAction: { ids in
            if ids.count == 1, let row = browser.rows.first(where: { $0.id == ids.first }) { workspace.activate(row) }
        }
        .focused(focus, equals: .list)
        .onKeyPress(.space) { quickLookSelection() }
        .onKeyPress(.return) { renameSelection() }
        .onKeyPress(.delete, phases: .down) { press in
            guard press.modifiers.contains(.command) else { return .ignored }
            let ids = browser.selectedIDs
            guard browser.canPerform(.trash, on: ids) else { return .ignored }
            workspace.trash(ids)
            return .handled
        }
        .accessibilityIdentifier("drive.table")
    }

    /// The comparator of the header follows the model, so a place that opens keeps the sort of the last one.
    private var sortOrder: Binding<[KeyPathComparator<DriveRow>]> {
        let browser = workspace.browser
        return Binding(
            get: {
                let order: SortOrder = browser.sortAscending ? .forward : .reverse
                return switch browser.sortKey {
                case .name: [KeyPathComparator(\DriveRow.entry.name, order: order)]
                case .date: [KeyPathComparator(\DriveRow.entry.updatedAt, order: order)]
                case .size: [KeyPathComparator(\DriveRow.entry.size, order: order)]
                case .owner: [KeyPathComparator(\DriveRow.entry.ownerName, order: order)]
                }
            },
            set: { comparators in
                guard let first = comparators.first else { return }
                let key: DriveSortKey = switch first.keyPath {
                case \DriveRow.entry.updatedAt: .date
                case \DriveRow.entry.size: .size
                case \DriveRow.entry.ownerName: .owner
                default: .name
                }
                browser.sortKey = key
                browser.sortAscending = first.order == .forward
            })
    }

    private func move(_ items: [DriveDragItem], into folder: DriveRow) {
        let ids = items.reduce(into: Set<String>()) { $0.formUnion($1.ids) }
        guard !ids.isEmpty else { return }
        workspace.move(ids, to: folder.id)
    }

    private func selectedRow() -> DriveRow? {
        let rows = workspace.browser.selectedRows
        return rows.count == 1 ? rows[0] : nil
    }

    private func quickLookSelection() -> KeyPress.Result {
        guard let row = selectedRow(), row.allows(.download) else { return .ignored }
        workspace.quickLook(row)
        return .handled
    }

    private func renameSelection() -> KeyPress.Result {
        guard let row = selectedRow(), row.allows(.rename) else { return .ignored }
        workspace.renamingID = row.id
        return .handled
    }
}

/// The name with its icon; an inline text field while the row is renamed.
private struct DriveNameCell: View {
    let workspace: DriveWorkspace
    let row: DriveRow

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: row.entry.symbol)
                .foregroundStyle(row.isFolder ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 18)
                .accessibilityHidden(true)
            if workspace.renamingID == row.id {
                RenameField(name: row.entry.name, commit: { workspace.rename(row.id, to: $0) }, cancel: { workspace.renamingID = nil })
            } else {
                Text(verbatim: row.entry.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("drive.name.\(row.id)")
    }
}

private struct RenameField: View {
    let name: String
    let commit: (String) -> Void
    let cancel: () -> Void
    @State private var text: String
    @State private var isDone = false
    @FocusState private var isFocused: Bool

    init(name: String, commit: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        self.name = name
        self.commit = commit
        self.cancel = cancel
        _text = State(initialValue: name)
    }

    var body: some View {
        TextField("Name", text: $text)
            .textFieldStyle(.roundedBorder)
            .focused($isFocused)
            .onAppear { isFocused = true }
            .onSubmit { finish(save: true) }
            .onExitCommand { finish(save: false) }
            .onChange(of: isFocused) { _, focused in
                if !focused { finish(save: true) }
            }
            .accessibilityIdentifier("drive.renameField")
    }

    private func finish(save: Bool) {
        guard !isDone else { return }
        isDone = true
        if save, !text.trimmingCharacters(in: .whitespaces).isEmpty { commit(text) } else { cancel() }
    }
}

/// The menu of a row or a selection. An item that is closed is disabled, and its tooltip says why.
struct DriveMenu: View {
    let workspace: DriveWorkspace
    let ids: Set<String>

    var body: some View {
        let browser = workspace.browser
        let rows = browser.rows.filter { ids.contains($0.id) }
        if rows.isEmpty {
            Button("New Folder…") { workspace.prompt = .newFolder }
                .disabled(!browser.canAddItems)
            Button("Upload…") { workspace.chooseFilesToUpload() }
                .disabled(!browser.canAddItems)
        } else if browser.view == .trash {
            item("Restore", "arrow.uturn.backward", .restore, rows) { workspace.restore(ids) }
            Divider()
            item("Delete Permanently…", "trash.slash", .deletePermanently, rows) { workspace.askToDeleteForGood(ids) }
        } else {
            if rows.count == 1, let row = rows.first {
                Button(row.isFolder ? "Open" : "Quick Look") { workspace.activate(row) }
                    .disabled(row.isFolder ? false : !row.allows(.download))
            }
            item("Download to…", "arrow.down.circle", .download, rows) { workspace.download(rows) }
            item("Share…", "person.crop.circle.badge.plus", .share, rows) { if let row = rows.first { workspace.share(row) } }
                .disabled(rows.count != 1 || !rows[0].allows(.share))
            Divider()
            item("Rename", "pencil", .rename, rows) { workspace.renamingID = rows.first?.id }
                .disabled(rows.count != 1 || !rows[0].allows(.rename))
            item("Move to…", "folder", .move, rows) { workspace.prompt = .move(ids: ids) }
            Divider()
            item("Move to Trash", "trash", .trash, rows) { workspace.trash(ids) }
        }
    }

    private func item(
        _ title: LocalizedStringKey, _ symbol: String, _ action: DriveAction, _ rows: [DriveRow], run: @escaping () -> Void
    ) -> some View {
        let reason = DriveAvailability.reason(for: action, rows: rows)
        return Button(action: run) { Label(title, systemImage: symbol) }
            .disabled(reason != nil)
            .help(reason.map { Text($0) } ?? Text(title))
    }
}
