import QuickLook
import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI
import UniformTypeIdentifiers

/// The content column while a Drive place is selected (plans/01 M8.1): path bar, the table of the place, the storage
/// bar, and the states of a place that cannot be shown.
struct DriveColumn: View {
    let workspace: DriveWorkspace
    var focus: FocusState<MailColumn?>.Binding
    @State private var isDropTarget = false

    var body: some View {
        @Bindable var workspace = workspace
        VStack(spacing: 0) {
            DrivePathBar(workspace: workspace)
            Divider()
            content
            Divider()
            DriveStorageBar(browser: workspace.browser)
        }
        .overlay {
            if isDropTarget && workspace.browser.canAddItems {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(TMColor.accent, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        // Finder files and folders. Only real file URLs: the file promise of a row dragged inside the table is no URL.
        .onDrop(of: [.fileURL], isTargeted: $isDropTarget) { providers in
            guard workspace.browser.canAddItems else { return false }
            loadFileURLs(from: providers) { workspace.upload($0) }
            return true
        }
        .onPasteCommand(of: [.fileURL]) { providers in
            loadFileURLs(from: providers) { workspace.upload($0) }
        }
        .quickLookPreview($workspace.previewURL)
        .toolbar { DriveToolbar(workspace: workspace) }
        .modifier(DriveDialogs(workspace: workspace))
        .accessibilityIdentifier("drive.column")
    }

    @ViewBuilder
    private var content: some View {
        let browser = workspace.browser
        switch browser.state {
        case .loading:
            LoadingStateView("Loading files…")
        case .loaded:
            DriveTable(workspace: workspace, focus: focus)
        case .empty:
            emptyView(browser)
        case .offline:
            if browser.rows.isEmpty {
                EmptyStateView(
                    title: "You are offline", systemImage: "wifi.slash", message: "Files are shown when the connection is back.",
                    action: StateAction("Try Again") { workspace.reload() })
            } else {
                VStack(spacing: 0) {
                    OfflineBanner(detail: "Showing the files from the last time you were online.")
                    DriveTable(workspace: workspace, focus: focus)
                }
            }
        case .driveDisabled:
            EmptyStateView(
                title: "Drive is not available", systemImage: "externaldrive.badge.xmark",
                message: "Drive is switched off for this account, or this sign-in has no access to it.")
        case .forbidden:
            PermissionDeniedView(reason: "Your account has no access to Drive.")
        case .failed(let failure):
            ErrorStateView(message: failure.message) { workspace.reload() }
        }
    }

    @ViewBuilder
    private func emptyView(_ browser: DriveBrowserModel) -> some View {
        if browser.isFiltering {
            EmptyStateView(title: "No matches", systemImage: "magnifyingglass", message: "No file or folder fits the search or the filter.")
        } else {
            switch browser.view {
            case .my:
                EmptyStateView(
                    title: browser.folderID == nil ? "No files yet" : "This folder is empty", systemImage: "folder",
                    message: browser.canAddItems ? "Drop files here, or choose Upload." : nil)
            case .shared:
                EmptyStateView(title: "Nothing shared with you", systemImage: "person.2", message: "Files others share with you show up here.")
            case .attachments:
                EmptyStateView(title: "No email attachments", systemImage: "paperclip", message: "Attachments of your messages show up here.")
            case .trash:
                EmptyStateView(title: "The trash is empty", systemImage: "trash")
            }
        }
    }
}

/// Reads the file URLs out of dropped or pasted providers and hands them over on the main actor.
@MainActor
private func loadFileURLs(from providers: [NSItemProvider], then handle: @escaping @MainActor ([URL]) -> Void) {
    Task {
        var urls: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
            }
            if let url { urls.append(url) }
        }
        handle(urls)
    }
}

// MARK: Path bar

private struct DrivePathBar: View {
    let workspace: DriveWorkspace

    var body: some View {
        let browser = workspace.browser
        HStack(spacing: 4) {
            crumb(Text(browser.view.title), id: nil, isLast: browser.path.isEmpty)
            ForEach(Array(browser.path.enumerated()), id: \.element.id) { index, item in
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                crumb(Text(verbatim: item.name), id: item.id, isLast: index == browser.path.count - 1)
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Path")
        .accessibilityIdentifier("drive.pathBar")
    }

    /// A step of the path. Dropping rows on it moves them there, in My Files.
    @ViewBuilder
    private func crumb(_ title: Text, id: String?, isLast: Bool) -> some View {
        let button = Button {
            workspace.open(folder: id)
        } label: {
            title.fontWeight(isLast ? .semibold : .regular)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("drive.crumb.\(id ?? "root")")
        if workspace.view == .my {
            button.dropDestination(for: DriveDragItem.self) { items, _ in
                let ids = items.reduce(into: Set<String>()) { $0.formUnion($1.ids) }
                guard !ids.isEmpty else { return false }
                workspace.move(ids, to: id)
                return true
            }
        } else {
            button
        }
    }
}

// MARK: Storage

private struct DriveStorageBar: View {
    let browser: DriveBrowserModel

    var body: some View {
        HStack(spacing: 10) {
            if let fraction = browser.storageFraction {
                ProgressView(value: fraction)
                    .tint(fraction > 0.9 ? TMColor.danger : TMColor.accent)
                    .frame(maxWidth: 180)
            }
            Text(summary)
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("drive.storage")
    }

    private var summary: String {
        guard let limit = browser.storageLimit else {
            return String(localized: "\(browser.storageUsed.fileSizeText) used")
        }
        return String(localized: "\(browser.storageUsed.fileSizeText) of \(limit.fileSizeText) used")
    }
}
