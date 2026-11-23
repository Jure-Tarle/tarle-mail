import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

enum DriveLayout: String {
    case list
    case grid
}

/// One place of Drive or one folder in it (plans/02 I8.1, I8.2): list or grid, sorting, search with a type filter,
/// the actions of a row as context menu and swipe, and an edit mode for several items at once.
///
/// On the iPhone a folder pushes the next screen and a file opens in Quick Look. On the iPad `openFile` takes the
/// file to the preview column instead.
struct DriveFolderView: View {
    @State private var model: DriveScreenModel
    private let title: String
    private let openFolder: (DriveRow) -> Void
    private let openFile: ((DriveRow) -> Void)?
    private let highlightedID: String?
    @SceneStorage("drive.layout") private var layout = DriveLayout.list
    @State private var searchText = ""
    @State private var promptText = ""

    init(
        session: AccountSession, transfers: DriveTransfers, view: DriveView, folderID: String? = nil, title: String,
        highlightedID: String? = nil, openFolder: @escaping (DriveRow) -> Void, openFile: ((DriveRow) -> Void)? = nil
    ) {
        _model = State(initialValue: DriveScreenModel(
            browser: DriveBrowserModel(session: session, view: view, folderID: folderID), transfers: transfers))
        self.title = title
        self.highlightedID = highlightedID
        self.openFolder = openFolder
        self.openFile = openFile
    }

    private var browser: DriveBrowserModel { model.browser }

    var body: some View {
        content
            .navigationTitle(model.isSelecting ? selectionTitle : (browser.path.last?.name ?? title))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Search Files")
            .onChange(of: searchText) { _, text in Task { await browser.updateSearch(text) } }
            .toolbar { toolbar }
            .modifier(DriveScreenDialogs(model: model, promptText: $promptText))
            .overlay { if model.isPreparing { PreparingOverlay { model.cancelPreparing() } } }
            .task { await model.start() }
            .onDisappear { model.stop() }
            .accessibilityIdentifier("drive-folder-\(browser.view.rawValue)")
    }

    private var selectionTitle: String {
        browser.selectedIDs.isEmpty ? String(localized: "Select Items") : String(localized: "\(browser.selectedIDs.count) Selected")
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch browser.state {
        case .loading:
            LoadingStateView("Loading files…")
        case .driveDisabled:
            EmptyStateView(
                title: "Drive is not available", systemImage: "externaldrive.badge.xmark",
                message: "Drive is switched off for this account, or this sign-in has no access to it.")
        case .forbidden:
            PermissionDeniedView(reason: "Your account has no access to Drive.")
        case .failed(let failure):
            LoadFailureView(failure: failure) { Task { await browser.reload() } }
        case .offline where browser.rows.isEmpty:
            LoadFailureView(failure: .offline) { Task { await browser.reload() } }
        case .empty:
            emptyState
        case .loaded, .offline:
            listing
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if browser.isFiltering {
            ContentUnavailableView.search(text: searchText)
        } else {
            switch (browser.view, browser.folderID) {
            case (.trash, _):
                EmptyStateView(title: "Trash is empty", systemImage: "trash", message: "Items you move to the trash wait here until you delete them for good.")
            case (.attachments, _):
                EmptyStateView(
                    title: "No email attachments", systemImage: "paperclip",
                    message: "Files that came with your messages are collected here.")
            case (.shared, nil):
                EmptyStateView(title: "Nothing shared with you", systemImage: "person.2", message: "Files and folders other people share with you show up here.")
            default:
                EmptyStateView(
                    title: "No files yet", systemImage: "folder",
                    message: browser.canAddItems ? "Upload files, photos or a folder to start." : "This folder is empty.",
                    action: browser.canAddItems ? StateAction("Upload from Files") { model.chooseFiles() } : nil)
            }
        }
    }

    private var listing: some View {
        Group {
            switch layout {
            case .list: list
            case .grid: grid
            }
        }
        .refreshable { await browser.reload() }
        .safeAreaInset(edge: .top, spacing: 0) {
            if browser.state == .offline { OfflineBanner(detail: "Showing the last list. Pull down to try again.") }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !model.isSelecting, browser.view == .my || browser.view == .trash { StorageIndicator(browser: browser) }
        }
    }

    private var list: some View {
        List(browser.rows) { row in
            Button { activate(row) } label: {
                DriveRowView(row: row, showsOwner: browser.view != .my, selection: selectionState(row))
            }
            .buttonStyle(.plain)
            .listRowBackground(row.id == highlightedID ? Color.accentColor.opacity(0.15) : nil)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) { trailingSwipe(row) }
            .swipeActions(edge: .leading, allowsFullSwipe: false) { leadingSwipe(row) }
            .contextMenu { menu(row) }
            .accessibilityIdentifier("drive-row-\(row.id)")
        }
        .listStyle(.plain)
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 12)], spacing: 16) {
                ForEach(browser.rows) { row in
                    Button { activate(row) } label: {
                        DriveCellView(row: row, selection: selectionState(row), isHighlighted: row.id == highlightedID)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { menu(row) }
                    .accessibilityIdentifier("drive-row-\(row.id)")
                }
            }
            .padding()
        }
    }

    private func selectionState(_ row: DriveRow) -> Bool? {
        model.isSelecting ? browser.selectedIDs.contains(row.id) : nil
    }

    private func activate(_ row: DriveRow) {
        if model.isSelecting {
            if browser.selectedIDs.contains(row.id) {
                browser.selectedIDs.remove(row.id)
            } else {
                browser.selectedIDs.insert(row.id)
            }
        } else if row.isFolder {
            guard !row.isTrashed else {
                model.notice = DriveAvailability.reason(for: .download, rows: [row])
                return
            }
            openFolder(row)
        } else if let openFile {
            openFile(row)
        } else {
            model.openFile(row)
        }
    }

    // MARK: Row actions

    @ViewBuilder
    private func menu(_ row: DriveRow) -> some View {
        if row.allows(.download) {
            Button("Save to Files", systemImage: "square.and.arrow.down") { model.saveToFiles(row) }
            Button("Send a Copy", systemImage: "square.and.arrow.up") { model.sendCopy(row) }
        }
        if row.allows(.rename) {
            Button("Rename", systemImage: "pencil") { begin(.rename(row)) }
        }
        if row.allows(.move) {
            Button("Move…", systemImage: "folder") { model.askToMove([row.id]) }
        }
        if row.allows(.share) {
            Button("Share…", systemImage: "person.badge.plus") { model.share(row) }
        }
        if row.allows(.restore) {
            Button("Restore", systemImage: "arrow.uturn.backward") { model.restore([row.id]) }
        }
        if row.allows(.trash) {
            Button("Move to Trash", systemImage: "trash", role: .destructive) { model.trash([row.id]) }
        }
        if row.allows(.deletePermanently) {
            Button("Delete Permanently…", systemImage: "trash.slash", role: .destructive) { model.askToDeleteForGood([row.id]) }
        }
        Button("Select", systemImage: "checkmark.circle") {
            model.isSelecting = true
            browser.selectedIDs = [row.id]
        }
        if let reason = closedReason(row) {
            Section {
                Button {} label: { Label(reason, systemImage: "lock") }
                    .disabled(true)
            }
        }
    }

    /// The first action that is closed for the row, in words, so the menu says why something is missing.
    private func closedReason(_ row: DriveRow) -> String? {
        [DriveAction.rename, .move, .share, .trash].lazy
            .filter { !row.allows($0) }
            .compactMap { DriveAvailability.reason(for: $0, rows: [row]) }
            .first
    }

    @ViewBuilder
    private func trailingSwipe(_ row: DriveRow) -> some View {
        if row.allows(.deletePermanently) {
            Button("Delete", systemImage: "trash.slash", role: .destructive) { model.askToDeleteForGood([row.id]) }
        }
        if row.allows(.trash) {
            Button("Trash", systemImage: "trash", role: .destructive) { model.trash([row.id]) }
        }
        if row.allows(.rename) {
            Button("Rename", systemImage: "pencil") { begin(.rename(row)) }
                .tint(.orange)
        }
    }

    @ViewBuilder
    private func leadingSwipe(_ row: DriveRow) -> some View {
        if row.allows(.restore) {
            Button("Restore", systemImage: "arrow.uturn.backward") { model.restore([row.id]) }
                .tint(.green)
        }
        if row.allows(.share) {
            Button("Share", systemImage: "person.badge.plus") { model.share(row) }
                .tint(.blue)
        }
        if row.allows(.move) {
            Button("Move", systemImage: "folder") { model.askToMove([row.id]) }
                .tint(.indigo)
        }
    }

    private func begin(_ prompt: DriveScreenModel.Prompt) {
        switch prompt {
        case .newFolder: promptText = ""
        case .rename(let row): promptText = row.entry.name
        default: break
        }
        model.prompt = prompt
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if model.isSelecting {
            ToolbarItem(placement: .topBarLeading) {
                Button(allSelected ? "Select None" : "Select All") {
                    browser.selectedIDs = allSelected ? [] : Set(browser.rows.map(\.id))
                }
                .accessibilityIdentifier("drive-select-all")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { model.isSelecting = false }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("drive-select-done")
            }
            ToolbarItemGroup(placement: .bottomBar) { selectionBar }
        } else {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if hasTransfers {
                    Button {
                        model.showsTransfers = true
                    } label: {
                        Label("Transfers", systemImage: model.transfers.uploads.activeCount > 0 ? "arrow.up.circle.fill" : "arrow.up.arrow.down.circle")
                    }
                    .accessibilityIdentifier("drive-transfers")
                }
                if browser.state == .loaded || browser.state == .offline || browser.state == .empty {
                    optionsMenu
                }
                if browser.canAddItems { addMenu }
            }
        }
    }

    private var hasTransfers: Bool {
        !model.transfers.uploads.items.isEmpty || !model.transfers.downloads.transfers.isEmpty
    }

    private var allSelected: Bool {
        !browser.rows.isEmpty && browser.selectedIDs.count == browser.rows.count
    }

    private var addMenu: some View {
        Menu {
            Button("New Folder", systemImage: "folder.badge.plus") { begin(.newFolder) }
                .accessibilityIdentifier("drive-new-folder")
            Button("Upload from Files", systemImage: "doc.badge.plus") { model.chooseFiles() }
                .accessibilityIdentifier("drive-upload-files")
            Button("Upload from Photos", systemImage: "photo.on.rectangle") { model.picker = .photos }
                .accessibilityIdentifier("drive-upload-photos")
            if CameraPicker.isAvailable {
                Button("Take Photo", systemImage: "camera") { model.picker = .camera }
                    .accessibilityIdentifier("drive-upload-camera")
            }
        } label: {
            Label("Add", systemImage: "plus")
        }
        .accessibilityIdentifier("drive-add")
    }

    private var optionsMenu: some View {
        @Bindable var browser = model.browser
        return Menu {
            Button("Select", systemImage: "checkmark.circle") { model.isSelecting = true }
                .disabled(browser.rows.isEmpty)
                .accessibilityIdentifier("drive-select")
            Picker("Layout", selection: $layout) {
                Label("List", systemImage: "list.bullet").tag(DriveLayout.list)
                Label("Grid", systemImage: "square.grid.2x2").tag(DriveLayout.grid)
            }
            .pickerStyle(.inline)
            Picker("Sort By", selection: $browser.sortKey) {
                ForEach(DriveSortKey.menuOrder, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("Order", selection: $browser.sortAscending) {
                Text("Ascending").tag(true)
                Text("Descending").tag(false)
            }
            .pickerStyle(.inline)
            Picker(
                "Show", selection: Binding(get: { browser.typeFilter }, set: { filter in Task { await browser.setTypeFilter(filter) } })
            ) {
                ForEach(DriveTypeFilter.menuOrder, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label("View Options", systemImage: "ellipsis.circle")
        }
        .accessibilityIdentifier("drive-options")
    }

    @ViewBuilder
    private var selectionBar: some View {
        let ids = browser.selectedIDs
        if browser.view == .trash {
            Button("Restore", systemImage: "arrow.uturn.backward") { model.restore(ids) }
                .disabled(ids.isEmpty)
                .accessibilityIdentifier("drive-bar-restore")
            Spacer()
            Button("Delete", systemImage: "trash.slash", role: .destructive) { model.askToDeleteForGood(ids) }
                .disabled(ids.isEmpty)
                .accessibilityIdentifier("drive-bar-delete")
        } else {
            Button("Move", systemImage: "folder") { model.askToMove(ids) }
                .disabled(ids.isEmpty)
                .accessibilityIdentifier("drive-bar-move")
            Spacer()
            Button("Share", systemImage: "person.badge.plus") {
                if let row = browser.selectedRows.first, ids.count == 1 {
                    model.share(row)
                } else {
                    model.notice = String(localized: "Choose one item to share.")
                }
            }
            .disabled(ids.isEmpty)
            .accessibilityIdentifier("drive-bar-share")
            Spacer()
            Button("Trash", systemImage: "trash", role: .destructive) { model.trash(ids) }
                .disabled(ids.isEmpty)
                .accessibilityIdentifier("drive-bar-trash")
        }
    }
}

// MARK: Rows

/// A row of the list: icon, name, details, and in the edit mode a selection mark.
struct DriveRowView: View {
    let row: DriveRow
    let showsOwner: Bool
    /// Nil outside the edit mode.
    let selection: Bool?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let lines = typeSize.isAccessibilitySize ? 3 : 1
        HStack(spacing: 12) {
            if let selection {
                Image(systemName: selection ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selection ? Color.accentColor : TMColor.secondaryLabel)
                    .accessibilityHidden(true)
            }
            Image(systemName: row.entry.symbol)
                .font(.title2)
                .foregroundStyle(row.isFolder ? Color.accentColor : TMColor.secondaryLabel)
                .frame(minWidth: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.entry.name)
                    .font(TMTypography.sender)
                    .foregroundStyle(row.isTrashed ? TMColor.secondaryLabel : TMColor.primaryLabel)
                    .lineLimit(lines)
                    .truncationMode(.middle)
                Text(verbatim: row.detailText(showsOwner: showsOwner))
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .lineLimit(lines)
            }
            Spacer(minLength: 0)
            if let text = row.entry.sharingText {
                Label(text, systemImage: row.entry.linkToken != nil ? "link" : "person.2")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .accessibilityLabel(Text(text))
            }
            if row.isFolder, selection == nil {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(TMColor.secondaryLabel)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selection == true ? .isSelected : [])
    }
}

/// A cell of the grid.
struct DriveCellView: View {
    let row: DriveRow
    let selection: Bool?
    let isHighlighted: Bool
    @ScaledMetric(relativeTo: .title) private var iconSize = 36

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: row.entry.symbol)
                .font(.system(size: iconSize))
                .foregroundStyle(row.isFolder ? Color.accentColor : TMColor.secondaryLabel)
                .frame(maxWidth: .infinity, minHeight: 72)
                .background(isHighlighted ? Color.accentColor.opacity(0.15) : TMColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 12))
                .overlay(alignment: .topLeading) {
                    if let selection {
                        Image(systemName: selection ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selection ? Color.accentColor : TMColor.secondaryLabel)
                            .padding(6)
                    }
                }
            Text(verbatim: row.entry.name)
                .font(TMTypography.secondary)
                .foregroundStyle(row.isTrashed ? TMColor.secondaryLabel : TMColor.primaryLabel)
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selection == true ? .isSelected : [])
    }
}

/// How much of the storage is used (plans/02 I8.1).
struct StorageIndicator: View {
    let browser: DriveBrowserModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let fraction = browser.storageFraction, let limit = browser.storageLimit {
                ProgressView(value: fraction)
                    .tint(fraction > 0.9 ? TMColor.danger : Color.accentColor)
                Text("\(browser.storageUsed.fileSizeText) of \(limit.fileSizeText) used")
            } else {
                Text("\(browser.storageUsed.fileSizeText) used")
            }
        }
        .font(TMTypography.secondary)
        // Secondary text on the bar material fails the contrast audit.
        .foregroundStyle(TMColor.primaryLabel)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("drive-storage")
    }
}

/// While a file is downloaded for the preview, "Save to Files" or "Send a Copy".
private struct PreparingOverlay: View {
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Preparing file…")
                .font(TMTypography.body)
            Button("Cancel", role: .cancel, action: cancel)
                .buttonStyle(.bordered)
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("drive-preparing")
    }
}
