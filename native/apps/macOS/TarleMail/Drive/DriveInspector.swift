import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// The detail column while Drive is open: what the selected item is, and its main actions.
struct DriveInspector: View {
    let workspace: DriveWorkspace

    var body: some View {
        let rows = workspace.browser.selectedRows
        Group {
            if rows.count == 1, let row = rows.first {
                details(of: row)
            } else if rows.count > 1 {
                EmptyStateView(title: "\(rows.count) items selected", systemImage: "square.stack")
            } else {
                EmptyStateView(title: "No item selected", systemImage: "doc", message: "Select a file or a folder to see its details.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("drive.inspector")
    }

    private func details(of row: DriveRow) -> some View {
        let entry = row.entry
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: entry.symbol)
                    .font(.system(size: 44))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                Text(verbatim: entry.name)
                    .font(TMTypography.screenTitle)
                    .textSelection(.enabled)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    line("Kind", Text(entry.kind == .folder ? "Folder" : "File"))
                    if !row.isFolder { line("Size", Text(entry.size.fileSizeText)) }
                    line("Modified", Text(entry.updatedAt, format: .dateTime.day().month(.abbreviated).year().hour().minute()))
                    line("Owner", Text(verbatim: entry.ownerName))
                    if let sharing = entry.sharingText { line("Sharing", Text(sharing)) }
                    if let source = entry.source { line("Message", Text(verbatim: source.subject)) }
                }
                HStack {
                    if row.allows(.download) {
                        Button("Quick Look", systemImage: "eye") { workspace.quickLook(row) }
                            .disabled(workspace.isPreparingPreview)
                    }
                    if row.allows(.share) {
                        Button("Share…", systemImage: "person.crop.circle.badge.plus") { workspace.share(row) }
                    }
                }
            }
            .padding(16)
        }
    }

    private func line(_ title: LocalizedStringKey, _ value: Text) -> some View {
        GridRow {
            Text(title)
                .foregroundStyle(TMColor.secondaryLabel)
                .gridColumnAlignment(.trailing)
            value
        }
        .font(.callout)
    }
}
