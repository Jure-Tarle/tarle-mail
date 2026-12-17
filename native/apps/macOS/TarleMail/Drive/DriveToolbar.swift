import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// The toolbar while a Drive place is open: add, filter, the actions of the selection, and the transfers.
struct DriveToolbar: ToolbarContent {
    let workspace: DriveWorkspace

    var body: some ToolbarContent {
        let browser = workspace.browser
        let selection = browser.selectedRows
        ToolbarItemGroup(placement: .primaryAction) {
            Button("New Folder", systemImage: "folder.badge.plus") { workspace.prompt = .newFolder }
                .disabled(!browser.canAddItems)
                .help(browser.canAddItems ? Text("New Folder") : Text("You can add items to My Files and to shared folders you may edit."))
                .accessibilityIdentifier("drive.newFolder")
            Button("Upload", systemImage: "square.and.arrow.up") { workspace.chooseFilesToUpload() }
                .disabled(!browser.canAddItems)
                .help(browser.canAddItems ? Text("Upload files and folders") : Text("You can add items to My Files and to shared folders you may edit."))
                .accessibilityIdentifier("drive.upload")
            Menu {
                Picker("Type", selection: Binding(get: { browser.typeFilter }, set: { workspace.setTypeFilter($0) })) {
                    ForEach(DriveTypeFilter.menuOrder, id: \.self) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Filter by Type", systemImage: browser.typeFilter == .all
                    ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            }
            .help("Filter by file type")
            .accessibilityIdentifier("drive.typeFilter")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if browser.view == .trash {
                action("Restore", "arrow.uturn.backward", .restore, selection, id: "drive.restore") { workspace.restore(browser.selectedIDs) }
            } else {
                action("Share", "person.crop.circle.badge.plus", .share, selection, id: "drive.share") {
                    if let row = selection.first { workspace.share(row) }
                }
                action("Download", "arrow.down.circle", .download, selection, id: "drive.download") { workspace.download(selection) }
                action("Move to Trash", "trash", .trash, selection, id: "drive.trash") { workspace.trash(browser.selectedIDs) }
            }
        }
        ToolbarItem(placement: .status) {
            TransfersButton(workspace: workspace)
        }
    }

    private func action(
        _ title: LocalizedStringKey, _ symbol: String, _ action: DriveAction, _ rows: [DriveRow], id: String,
        run: @escaping () -> Void
    ) -> some View {
        var reason = DriveAvailability.reason(for: action, rows: rows)
        if reason == nil, rows.count > 1, action == .share { reason = "Share one item at a time." }
        return Button(title, systemImage: symbol, action: run)
            .disabled(reason != nil)
            .help(reason.map { Text($0) } ?? Text(title))
            .accessibilityIdentifier(id)
    }
}

/// The button of the transfer popover, with the number of open transfers.
private struct TransfersButton: View {
    let workspace: DriveWorkspace

    var body: some View {
        @Bindable var workspace = workspace
        let transfers = workspace.transfers
        let open = transfers.uploads.activeCount + transfers.downloads.transfers.filter { $0.state == .downloading }.count
        let failed = transfers.uploads.items.contains { if case .failed = $0.state { true } else { false } }
        Button {
            workspace.showsTransfers.toggle()
        } label: {
            Label("Transfers", systemImage: failed ? "exclamationmark.arrow.triangle.2.circlepath" : "arrow.up.arrow.down.circle")
        }
        .overlay(alignment: .topTrailing) {
            if open > 0 {
                Text("\(open)")
                    .font(.caption2.bold())
                    .foregroundStyle(TMColor.onAccent)
                    .padding(.horizontal, 4)
                    .background(TMColor.accent, in: Capsule())
                    .offset(x: 4, y: -4)
                    .accessibilityHidden(true)
            }
        }
        .help("Uploads and downloads")
        .popover(isPresented: $workspace.showsTransfers, arrowEdge: .bottom) {
            TransfersView(transfers: transfers)
        }
        .accessibilityIdentifier("drive.transfers")
    }
}
