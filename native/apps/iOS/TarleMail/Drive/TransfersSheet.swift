import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// The upload queue and the running downloads: progress, pause, resume, cancel and retry, and the quota message
/// (plans/02 I8.3).
struct TransfersSheet: View {
    let transfers: DriveTransfers
    @Environment(\.dismiss) private var dismiss

    private var uploads: UploadQueueModel { transfers.uploads }
    private var downloads: DownloadModel { transfers.downloads }

    var body: some View {
        NavigationStack {
            Group {
                if uploads.items.isEmpty && downloads.transfers.isEmpty {
                    EmptyStateView(title: "No transfers", systemImage: "arrow.up.arrow.down.circle", message: "Uploads and downloads show here while they run.")
                } else {
                    list
                }
            }
            .navigationTitle("Transfers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("drive-transfers-done")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("Pause All", systemImage: "pause") { uploads.pauseAll() }
                        Button("Resume All", systemImage: "play") { uploads.resumeAll() }
                        Button("Clear Finished", systemImage: "checkmark.circle") {
                            transfers.clearFinishedUploads()
                            downloads.clearFinished()
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                    .disabled(uploads.items.isEmpty && downloads.transfers.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("drive-transfers-sheet")
    }

    private var list: some View {
        List {
            if uploads.quotaExceeded {
                Section {
                    Label(UploadFailure.quotaExceeded.message, systemImage: "externaldrive.badge.exclamationmark")
                        .foregroundStyle(TMColor.danger)
                        .accessibilityIdentifier("drive-quota-message")
                }
            }
            if transfers.isOnExpensiveNetwork, uploads.activeCount > 0 {
                Section {
                    Label("You are on a mobile connection. Large uploads can use a lot of your data plan.", systemImage: "antenna.radiowaves.left.and.right")
                        .font(TMTypography.secondary)
                        .foregroundStyle(TMColor.secondaryLabel)
                }
            }
            if !uploads.items.isEmpty {
                Section("Uploads") {
                    ForEach(uploads.items) { item in
                        UploadRow(item: item, uploads: uploads) { Task { await transfers.cancelUpload(item.id) } }
                    }
                }
            }
            if !downloads.transfers.isEmpty {
                Section("Downloads") {
                    ForEach(downloads.transfers) { transfer in
                        DownloadRow(transfer: transfer, downloads: downloads)
                    }
                }
            }
        }
    }
}

private struct UploadRow: View {
    let item: UploadItem
    let uploads: UploadQueueModel
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: item.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                controls
            }
            if item.state != .done {
                ProgressView(value: item.fraction)
                    .tint(isFailed ? TMColor.danger : Color.accentColor)
            }
            Text(status)
                .font(TMTypography.secondary)
                .foregroundStyle(isFailed ? TMColor.danger : TMColor.secondaryLabel)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("drive-upload-\(item.name)")
    }

    private var isFailed: Bool {
        if case .failed = item.state { return true }
        return false
    }

    private var status: String {
        switch item.state {
        case .queued: String(localized: "Waiting…")
        case .uploading: "\(item.sentBytes.fileSizeText) / \(item.size.fileSizeText)"
        case .paused: String(localized: "Paused")
        case .failed(let failure): failure.message
        case .done: String(localized: "Uploaded")
        }
    }

    @ViewBuilder
    private var controls: some View {
        HStack(spacing: 14) {
            switch item.state {
            case .queued, .uploading:
                Button("Pause", systemImage: "pause.circle") { uploads.pause(item.id) }
            case .paused:
                Button("Resume", systemImage: "play.circle") { uploads.resume(item.id) }
            case .failed:
                Button("Retry", systemImage: "arrow.clockwise.circle") { uploads.retry(item.id) }
            case .done:
                EmptyView()
            }
            if item.state != .done {
                Button("Cancel Upload", systemImage: "xmark.circle", role: .destructive, action: cancel)
            }
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .buttonStyle(.borderless)
    }
}

private struct DownloadRow: View {
    let transfer: DownloadTransfer
    let downloads: DownloadModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: transfer.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                HStack(spacing: 14) {
                    switch transfer.state {
                    case .downloading:
                        Button("Pause", systemImage: "pause.circle") { downloads.pause(transfer.id) }
                    case .paused, .failed:
                        Button("Resume", systemImage: "play.circle") { downloads.resume(transfer.id) }
                    case .done:
                        EmptyView()
                    }
                    Button("Cancel Download", systemImage: "xmark.circle", role: .destructive) { downloads.cancel(transfer.id) }
                }
                .labelStyle(.iconOnly)
                .font(.title3)
                .buttonStyle(.borderless)
            }
            if transfer.state != .done {
                ProgressView(value: transfer.fraction)
            }
            Text(status)
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
        }
        .accessibilityElement(children: .contain)
    }

    private var status: String {
        switch transfer.state {
        case .downloading: "\(transfer.receivedBytes.fileSizeText) / \(transfer.totalBytes.fileSizeText)"
        case .paused: String(localized: "Paused")
        case .failed(let failure): failure.userMessage
        case .done: String(localized: "Downloaded")
        }
    }
}
