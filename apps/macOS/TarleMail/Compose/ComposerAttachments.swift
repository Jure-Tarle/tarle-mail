import AppKit
import SwiftUI
import TMDesign
import TMFeatures
import UniformTypeIdentifiers

/// Reads files for the composer (drag and drop, paste, the file dialog) and hands them to the model, which uploads
/// them or marks them over the limit (plans/01 M5.2).
@MainActor
@Observable
final class AttachmentIntake {
    /// Thumbnails of image attachments by `name|size`; the model does not keep the data.
    private(set) var previews: [String: NSImage] = [:]
    private(set) var failures: [String] = []

    static func key(name: String, size: Int) -> String { "\(name)|\(size)" }

    func add(urls: [URL], to model: ComposerModel) async {
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try await Task.detached { try Data(contentsOf: url, options: .mappedIfSafe) }.value
                let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                await add(name: url.lastPathComponent, type: type, data: data, to: model)
            } catch {
                failures.append(url.lastPathComponent)
            }
        }
    }

    func add(name: String, type: String, data: Data, to model: ComposerModel) async {
        if type.hasPrefix("image/"), let image = NSImage(data: data) {
            previews[Self.key(name: name, size: data.count)] = image
        }
        await model.addAttachment(name: name, type: type, data: data)
    }

    /// Files and images from a drop or the pasteboard.
    func add(providers: [NSItemProvider], to model: ComposerModel) async {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
                let url = await Self.fileURL(from: provider)
            {
                await add(urls: [url], to: model)
            } else if let image = await Self.imageData(from: provider) {
                await add(name: String(localized: "Pasted Image.png"), type: "image/png", data: image, to: model)
            }
        }
    }

    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
    }

    private static func imageData(from provider: NSItemProvider) async -> Data? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.png.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }
}

/// The attachments of the message as a row of cards, with the Drive link offer for files over the limit.
struct ComposerAttachmentsView: View {
    let model: ComposerModel
    let intake: AttachmentIntake

    var body: some View {
        if !model.attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(model.attachments) { attachment in
                        AttachmentCardView(attachment: attachment, model: model, preview: preview(of: attachment))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .background(TMColor.secondaryBackground)
            .accessibilityIdentifier("composer.attachments")
        }
    }

    private func preview(of attachment: ComposerAttachment) -> NSImage? {
        intake.previews[AttachmentIntake.key(name: attachment.name, size: attachment.size)]
    }
}

private struct AttachmentCardView: View {
    let attachment: ComposerAttachment
    let model: ComposerModel
    let preview: NSImage?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            thumbnail
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: attachment.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                status
            }
            Button {
                model.removeAttachment(attachment.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
            .foregroundStyle(TMColor.secondaryLabel)
            .help("Remove attachment")
            .accessibilityLabel(Text("Remove \(attachment.name)"))
        }
        .padding(8)
        .frame(maxWidth: 280, alignment: .leading)
        .background(TMColor.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(TMColor.separator))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.attachment")
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let preview {
            Image(nsImage: preview)
                .resizable()
                .scaledToFill()
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .accessibilityHidden(true)
        } else {
            Image(systemName: "doc")
                .font(.title2)
                .frame(width: 36, height: 36)
                .foregroundStyle(TMColor.secondaryLabel)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var status: some View {
        let size = ByteCountFormatter.string(fromByteCount: Int64(attachment.size), countStyle: .file)
        switch attachment.state {
        case .uploading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Uploading \(size)…")
            }
            .font(.caption)
            .foregroundStyle(TMColor.secondaryLabel)
        case .uploaded:
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: size)
                    .font(.caption)
                    .foregroundStyle(TMColor.secondaryLabel)
                if attachment.suggestsDriveLink {
                    Text("Large file. A Drive link keeps the message small.")
                        .font(.caption)
                        .foregroundStyle(TMColor.secondaryLabel)
                }
            }
        case .overLimit(let canUseDrive):
            VStack(alignment: .leading, spacing: 2) {
                if !attachment.sendAsDriveLink {
                    Text("\(size) is over the limit for attachments.")
                        .font(.caption)
                        .foregroundStyle(TMColor.danger)
                }
                if canUseDrive {
                    Toggle("Send as Drive link", isOn: Binding(
                        get: { attachment.sendAsDriveLink },
                        set: { model.setDriveLink($0, for: attachment.id) }))
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .accessibilityIdentifier("composer.driveLink")
                    if attachment.sendAsDriveLink {
                        Text("Anyone who has the link can open the file. The link does not expire.")
                            .font(.caption)
                            .foregroundStyle(TMColor.secondaryLabel)
                            .accessibilityIdentifier("composer.driveLink.notice")
                        driveLinkStatus(size: size)
                    }
                } else {
                    Text("Drive is not available for this account. Remove the file.")
                        .font(.caption)
                        .foregroundStyle(TMColor.secondaryLabel)
                }
            }
        case .failed(let failure):
            Text(verbatim: failure.message)
                .font(.caption)
                .foregroundStyle(TMColor.danger)
        }
    }

    /// The upload to Drive that follows the choice, and the link it ends in.
    @ViewBuilder
    private func driveLinkStatus(size: String) -> some View {
        switch attachment.driveLink {
        case .none:
            EmptyView()
        case .uploading(let fraction):
            VStack(alignment: .leading, spacing: 2) {
                Text("Uploading \(size) to Drive…")
                    .font(.caption)
                    .foregroundStyle(TMColor.secondaryLabel)
                ProgressView(value: fraction)
                    .controlSize(.small)
                    .accessibilityIdentifier("composer.driveLink.progress")
            }
        case .uploaded:
            Label("Uploaded to Drive, private until you send", systemImage: "icloud.and.arrow.up")
                .font(.caption)
                .foregroundStyle(TMColor.secondaryLabel)
                .accessibilityIdentifier("composer.driveLink.uploaded")
        case .ready:
            Label("Drive link ready", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(TMColor.secondaryLabel)
                .accessibilityIdentifier("composer.driveLink.ready")
        case .failed(let failure):
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: failure.message)
                    .font(.caption)
                    .foregroundStyle(TMColor.danger)
                Button("Try Again") { model.retryDriveLink(for: attachment.id) }
                    .buttonStyle(.link)
                    .font(.caption)
                    .accessibilityIdentifier("composer.driveLink.retry")
            }
        }
    }
}
