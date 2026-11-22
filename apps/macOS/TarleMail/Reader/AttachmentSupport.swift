import AppKit
import QuickLookUI
import SwiftUI
import TMDesign
import TMFeatures
import TMJMAP
import TMModel

enum AttachmentError: Error {
    /// The environment has no JMAP client to download with (the UI test environment).
    case unavailable
}

/// Downloads attachments with the account's key into files (JMAP blob download, streamed to disk).
@MainActor
struct AttachmentLoader {
    let session: AccountSession

    /// Downloads into `file`, replacing what is there.
    func download(_ attachment: Attachment, to file: URL) async throws {
        guard let backend = session.services.backend as? JMAPMailBackend else { throw AttachmentError.unavailable }
        try await backend.client.download(blob: attachment.blobId, name: Self.fileName(of: attachment), type: attachment.type, to: file)
    }

    /// Downloads into a fresh temporary directory, for Quick Look.
    func downloadForPreview(_ attachment: Attachment) async throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "TarleMailAttachments").appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: Self.fileName(of: attachment))
        try await download(attachment, to: file)
        return file
    }

    /// The name from the message is only a name: no path, no hidden file.
    static func fileName(of attachment: Attachment) -> String {
        let raw = attachment.name ?? ""
        let cleaned = raw.split(whereSeparator: { "/\\:".contains($0) || $0.isNewline }).last.map(String.init) ?? ""
        let name = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        return name.isEmpty ? String(localized: "Attachment") : name
    }
}

/// The Quick Look panel of the app, one file at a time.
@MainActor
final class QuickLookPreview: NSObject, @preconcurrency QLPreviewPanelDataSource {
    static let shared = QuickLookPreview()
    private var item: URL?

    func show(_ url: URL) {
        item = url
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        item == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        item as NSURL?
    }
}

/// One attachment of the open message: name, size, Quick Look and Save.
struct AttachmentCard: View {
    let attachment: Attachment
    let loader: AttachmentLoader
    @State private var isWorking = false
    @State private var failure: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(TMColor.accent)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: AttachmentLoader.fileName(of: attachment))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: failure ?? ByteCountFormatter.string(fromByteCount: Int64(attachment.size), countStyle: .file))
                    .font(.caption)
                    .foregroundStyle(failure == nil ? Color.secondary : Color.red)
            }
            Spacer(minLength: 8)
            if isWorking { ProgressView().controlSize(.small) }
            Button("Quick Look", systemImage: "eye") { Task { await preview() } }
                .labelStyle(.iconOnly)
                .help("Quick Look")
            Button("Save…", systemImage: "square.and.arrow.down") { Task { await save() } }
                .labelStyle(.iconOnly)
                .help("Save…")
        }
        .disabled(isWorking)
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.attachment")
    }

    private var symbol: String {
        if attachment.type.hasPrefix("image/") { return "photo" }
        if attachment.type == "application/pdf" { return "doc.richtext" }
        return "doc"
    }

    private func preview() async {
        await run { QuickLookPreview.shared.show(try await loader.downloadForPreview(attachment)) }
    }

    private func save() async {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = AttachmentLoader.fileName(of: attachment)
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        await run { try await loader.download(attachment, to: destination) }
    }

    private func run(_ work: () async throws -> Void) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await work()
            failure = nil
        } catch AttachmentError.unavailable {
            failure = String(localized: "Attachments cannot be downloaded in this environment.")
        } catch {
            failure = String(localized: "The attachment could not be downloaded.")
        }
    }
}

