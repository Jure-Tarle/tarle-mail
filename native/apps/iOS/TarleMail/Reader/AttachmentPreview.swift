import QuickLook
import SwiftUI
import TMFeatures
import TMModel

/// Downloads an attachment into a protected temporary file for Quick Look and sharing.
@MainActor
enum AttachmentLoader {
    static func download(_ attachment: Attachment, session: AccountSession, cache: AttachmentCache = AttachmentCache()) async throws -> URL {
        // Fetched ahead of time (plans/02 I7.1): opens without a connection.
        if let cached = cache.cached(account: session.id, blob: attachment.blobId, name: fileName(for: attachment)) {
            return cached
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: "attachments-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        let name = fileName(for: attachment)
        let destination = directory.appending(path: name)
        try await session.services.backend.downloadAttachment(
            blobId: attachment.blobId, name: name, type: attachment.type, to: destination)
        return destination
    }

    /// The server controls the name: keep a single path component.
    static func fileName(for attachment: Attachment) -> String {
        let raw = attachment.name?.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "." || trimmed == ".." ? String(localized: "Attachment") : trimmed
    }
}

/// An attachment opened in Quick Look.
struct PreviewItem: Identifiable {
    let url: URL
    var id: URL { url }
}

/// `QLPreviewController` in its own navigation bar, with a Done button. Quick Look brings sharing and "Save to Files".
struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL
    let onDone: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        controller.navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .done, primaryAction: UIAction { _ in onDone() })
        return UINavigationController(rootViewController: controller)
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL

        init(url: URL) {
            self.url = url
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            url as NSURL
        }
    }
}
