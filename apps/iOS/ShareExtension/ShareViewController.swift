import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The Share Extension (plans/02 I5.5): takes text, links, images and files from another app and leaves them for Tarle
/// Mail in the app group (`SharedHandoff`). The app opens a composer with them the next time it is active. Files are
/// copied on disk, never held in memory, so the extension stays below its memory limit.
final class ShareViewController: UIViewController {
    private let state = ShareState()

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareStatusView(state: state) { [weak self] in self?.finish() })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        Task { await state.save(items) }
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }
}

@MainActor
@Observable
final class ShareState {
    enum Phase: Equatable {
        case saving
        case saved
        case failed(String)
    }

    private(set) var phase: Phase = .saving

    func save(_ items: [NSExtensionItem]) async {
        guard let directory = SharedHandoff.directory() else {
            phase = .failed(
                String(localized: "Sharing to Tarle Mail is not set up in this build. It needs the app group of the app."))
            return
        }
        let id = UUID().uuidString
        let folder = SharedHandoff.folder(for: id, in: directory)
        var manifest = SharedManifest(id: id, createdAt: .now, title: nil, text: nil, urls: [], files: [])
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            manifest.title = items.compactMap { $0.attributedTitle?.string }.first { !$0.isEmpty }
            for item in items {
                for provider in item.attachments ?? [] {
                    await Self.ingest(provider, into: folder, manifest: &manifest)
                }
            }
            guard manifest.text != nil || !manifest.urls.isEmpty || !manifest.files.isEmpty else {
                SharedHandoff.remove(id, in: directory)
                phase = .failed(String(localized: "There is nothing in this item that Tarle Mail can send."))
                return
            }
            try SharedHandoff.write(manifest, in: directory)
            phase = .saved
        } catch {
            SharedHandoff.remove(id, in: directory)
            phase = .failed(error.localizedDescription)
        }
    }

    /// Files go to disk; a web link and text go into the manifest.
    private static func ingest(_ provider: NSItemProvider, into folder: URL, manifest: inout SharedManifest) async {
        let fileTypes: [UTType] = [.image, .movie, .pdf, .data]
        if let type = fileTypes.first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) }),
            !provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) || type != .data,
            let name = await copyFile(of: provider, type: type, to: folder)
        {
            manifest.files.append(name)
        } else if provider.canLoadObject(ofClass: URL.self), let url = await loadURL(from: provider), !url.isFileURL {
            manifest.urls.append(url.absoluteString)
        } else if provider.canLoadObject(ofClass: String.self), let text = await loadText(from: provider), !text.isEmpty {
            manifest.text = [manifest.text, text].compactMap { $0 }.joined(separator: "\n\n")
        }
    }

    private static func copyFile(of provider: NSItemProvider, type: UTType, to folder: URL) async -> String? {
        await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                // The system removes its copy when this closure returns, so the copy happens here.
                var name = url.lastPathComponent
                if FileManager.default.fileExists(atPath: folder.appending(path: name).path) { name = UUID().uuidString.prefix(8) + "-" + name }
                do {
                    try FileManager.default.copyItem(at: url, to: folder.appending(path: name))
                    continuation.resume(returning: name)
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func loadURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
    }

    private static func loadText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: String.self) { text, _ in continuation.resume(returning: text) }
        }
    }
}

private struct ShareStatusView: View {
    let state: ShareState
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            switch state.phase {
            case .saving:
                ProgressView("Saving…")
            case .saved:
                Image(systemName: "checkmark.circle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                Text("Saved for Tarle Mail")
                    .font(.headline)
                Text("Open Tarle Mail to finish and send your message.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Button("Done", action: onDone)
                    .buttonStyle(.borderedProminent)
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(verbatim: message)
                    .multilineTextAlignment(.center)
                Button("Close", action: onDone)
                    .buttonStyle(.bordered)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}
