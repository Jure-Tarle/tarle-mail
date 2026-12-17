import AppKit
import QuickLookUI
import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// What "Save Attachments…" wrote and which names failed.
struct SavedAttachments: Equatable {
    var saved: [URL]
    var failed: [String]
}

/// Downloads attachments with the account's key into files (JMAP blob download, streamed to disk).
@MainActor
struct AttachmentLoader {
    let session: AccountSession

    /// Downloads into `file`, replacing what is there.
    func download(_ attachment: Attachment, to file: URL) async throws {
        try await session.services.backend.downloadAttachment(
            blobId: attachment.blobId, name: Self.fileName(of: attachment), type: attachment.type, to: file)
    }

    /// Downloads into a fresh temporary directory, for Quick Look.
    func downloadForPreview(_ attachment: Attachment) async throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "TarleMailAttachments").appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: Self.fileName(of: attachment))
        try await download(attachment, to: file)
        return file
    }

    /// Downloads every attachment into `directory`. A file that is already there is never replaced: the new one gets
    /// " 2", " 3" … before its extension. One download failing does not stop the others.
    func saveAll(_ attachments: [Attachment], to directory: URL) async -> SavedAttachments {
        var result = SavedAttachments(saved: [], failed: [])
        for attachment in attachments {
            let file = Self.freeFile(for: Self.fileName(of: attachment), in: directory)
            do {
                try await download(attachment, to: file)
                result.saved.append(file)
            } catch {
                try? FileManager.default.removeItem(at: file)
                result.failed.append(Self.fileName(of: attachment))
            }
        }
        return result
    }

    /// `name` in `directory`, or the first of "name 2.ext", "name 3.ext" … that does not exist yet.
    static func freeFile(for name: String, in directory: URL) -> URL {
        let manager = FileManager.default
        var candidate = directory.appending(path: name)
        let base = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        var number = 2
        while manager.fileExists(atPath: candidate.path) {
            candidate = directory.appending(path: ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            number += 1
        }
        return candidate
    }

    /// The name from the message is only a name: no path, no hidden file.
    static func fileName(of attachment: Attachment) -> String {
        let raw = attachment.name ?? ""
        let cleaned = raw.split(whereSeparator: { "/\\:".contains($0) || $0.isNewline }).last.map(String.init) ?? ""
        let name = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        return name.isEmpty ? String(localized: "Attachment") : name
    }
}

/// The folder panel of "Save Attachments…".
@MainActor
enum AttachmentFolderPicker {
    static func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Save")
        panel.message = String(localized: "Choose a folder for the attachments.")
        return panel.runModal() == .OK ? panel.url : nil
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

/// One attachment of the open message: name, size, Quick Look, Save and Save to Drive.
struct AttachmentCard: View {
    let attachment: Attachment
    /// The message the attachment belongs to.
    let messageID: String
    let model: MailWindowModel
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
            if canSaveToDrive {
                Menu {
                    driveButton
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .labelStyle(.iconOnly)
                .fixedSize()
                .help("More")
                .accessibilityIdentifier("reader.attachment.more")
            }
        }
        .disabled(isWorking)
        .contextMenu {
            Button("Quick Look", systemImage: "eye") { Task { await preview() } }
            Button("Save…", systemImage: "square.and.arrow.down") { Task { await save() } }
            if canSaveToDrive { driveButton }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.attachment")
    }

    private var canSaveToDrive: Bool { !model.driveSavable([attachment]).isEmpty }

    private var driveButton: some View {
        Button("Save to Drive", systemImage: "icloud.and.arrow.up") { Task { await saveToDrive() } }
            .accessibilityIdentifier("reader.attachment.saveToDrive")
    }

    private var symbol: String {
        if attachment.type.hasPrefix("image/") { return "photo" }
        if attachment.type == "application/pdf" { return "doc.richtext" }
        return "doc"
    }

    private func preview() async {
        await run { QuickLookPreview.shared.show(try await loader.downloadForPreview(attachment)) }
    }

    /// The window's notice says how it went, with "Show in Drive" on success.
    private func saveToDrive() async {
        isWorking = true
        defer { isWorking = false }
        await model.saveToDrive([attachment], ofMessage: messageID)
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
        } catch {
            failure = String(localized: "The attachment could not be downloaded.")
        }
    }
}

