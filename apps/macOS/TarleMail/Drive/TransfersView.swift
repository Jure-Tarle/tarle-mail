import AppKit
import SwiftUI
import TMDesign
import TMFeatures

/// The queue popover (plans/01 M8.3): uploads with progress, pause, resume, cancel and retry, the quota notice, and
/// the downloads.
struct TransfersView: View {
    let transfers: DriveTransfers

    var body: some View {
        let uploads = transfers.uploads
        let downloads = transfers.downloads
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Transfers")
                    .font(TMTypography.sectionTitle)
                Spacer()
                Menu {
                    Button("Pause All") { uploads.pauseAll() }
                        .disabled(uploads.activeCount == 0)
                    Button("Resume All") { uploads.resumeAll() }
                    Divider()
                    Button("Clear Finished") {
                        uploads.clearFinished()
                        downloads.clearFinished()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Transfer options")
                .accessibilityIdentifier("transfers.menu")
            }
            .padding(12)
            Divider()
            if uploads.quotaExceeded {
                Label("Your storage is full. Empty the trash or free up space, then retry.", systemImage: "externaldrive.badge.exclamationmark")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.danger)
                    .padding(12)
                    .accessibilityIdentifier("transfers.quota")
                Divider()
            }
            if let failure = uploads.lastError {
                Label(failure.message, systemImage: "exclamationmark.triangle")
                    .font(TMTypography.secondary)
                    .padding(12)
                Divider()
            }
            if uploads.items.isEmpty && downloads.transfers.isEmpty {
                Text("No transfers")
                    .foregroundStyle(TMColor.secondaryLabel)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(uploads.items) { item in
                            UploadRow(queue: uploads, item: item)
                            Divider()
                        }
                        ForEach(downloads.transfers) { transfer in
                            DownloadRow(model: downloads, transfer: transfer)
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 320)
            }
        }
        .frame(width: 360)
        .accessibilityIdentifier("transfers.popover")
    }
}

private struct UploadRow: View {
    let queue: UploadQueueModel
    let item: UploadItem

    var body: some View {
        TransferRow(
            name: item.name, symbol: "arrow.up.circle", progress: showsProgress ? item.fraction : nil, status: status,
            isFailed: isFailed
        ) {
            switch item.state {
            case .queued, .uploading:
                button("Pause", "pause.circle", id: "transfer.pause") { queue.pause(item.id) }
            case .paused:
                button("Resume", "play.circle", id: "transfer.resume") { queue.resume(item.id) }
            case .failed:
                button("Retry", "arrow.clockwise.circle", id: "transfer.retry") { queue.retry(item.id) }
            case .done:
                EmptyView()
            }
            if item.state != .done {
                button("Cancel", "xmark.circle", id: "transfer.cancel") { Task { await queue.cancel(item.id) } }
            }
        }
        .accessibilityIdentifier("transfer.upload.\(item.name)")
    }

    private var showsProgress: Bool {
        if case .failed = item.state { return false }
        return item.state != .done
    }

    private var isFailed: Bool {
        if case .failed = item.state { true } else { false }
    }

    private var status: Text {
        switch item.state {
        case .queued: Text("Waiting…")
        case .uploading: Text("Uploading… \(item.fraction.formatted(.percent.precision(.fractionLength(0))))")
        case .paused: Text("Paused")
        case .failed(let failure): Text(verbatim: failure.message)
        case .done: Text("Uploaded")
        }
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .help(title)
            .accessibilityLabel(title)
            .accessibilityIdentifier(id)
    }
}

private struct DownloadRow: View {
    let model: DownloadModel
    let transfer: DownloadTransfer

    var body: some View {
        TransferRow(
            name: transfer.name, symbol: "arrow.down.circle", progress: isActive ? transfer.fraction : nil, status: status,
            isFailed: isFailed
        ) {
            switch transfer.state {
            case .downloading:
                button("Pause", "pause.circle", id: "transfer.pause") { model.pause(transfer.id) }
            case .paused, .failed:
                button("Resume", "play.circle", id: "transfer.resume") { model.resume(transfer.id) }
            case .done:
                button("Show in Finder", "magnifyingglass.circle", id: "transfer.reveal") {
                    NSWorkspace.shared.activateFileViewerSelecting([transfer.destination])
                }
            }
            if transfer.state != .done {
                button("Cancel", "xmark.circle", id: "transfer.cancel") { model.cancel(transfer.id) }
            }
        }
        .accessibilityIdentifier("transfer.download.\(transfer.name)")
    }

    private var isActive: Bool {
        switch transfer.state {
        case .downloading, .paused: true
        case .failed, .done: false
        }
    }

    private var isFailed: Bool {
        if case .failed = transfer.state { true } else { false }
    }

    private var status: Text {
        switch transfer.state {
        case .downloading: Text("Downloading… \(transfer.fraction.formatted(.percent.precision(.fractionLength(0))))")
        case .paused: Text("Paused")
        case .failed(let failure): Text(verbatim: failure.message)
        case .done: Text("Saved")
        }
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .help(title)
            .accessibilityLabel(title)
            .accessibilityIdentifier(id)
    }
}

private struct TransferRow<Actions: View>: View {
    let name: String
    let symbol: String
    let progress: Double?
    let status: Text
    let isFailed: Bool
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(TMColor.secondaryLabel)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let progress {
                    ProgressView(value: progress)
                }
                status
                    .font(TMTypography.secondary)
                    .foregroundStyle(isFailed ? TMColor.danger : TMColor.secondaryLabel)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            HStack(spacing: 4) { actions }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }
}
