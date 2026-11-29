import SwiftUI
import TMDesign
import TMFeatures
import TMModel
import UniformTypeIdentifiers

/// View Original: the raw RFC 5322 source of a message as plain monospaced text, with Copy and Share. The source is
/// text only; nothing in it is rendered or loaded.
struct OriginalMessageView: View {
    let session: AccountSession
    let emailID: String
    @State private var state = LoadState.loading
    @Environment(ToastCenter.self) private var toasts

    private enum LoadState {
        case loading
        case loaded(OriginalSource)
        case failed(LoadFailure)
    }

    var body: some View {
        content
            .navigationTitle("Original Message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .task(id: emailID) { await load() }
            .onDisappear { OriginalFile.remove(session: session, emailID: emailID) }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .loading:
            LoadingStateView("Loading the source…")
        case .failed(let failure):
            LoadFailureView(failure: failure) { Task { await load() } }
        case .loaded(let source):
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if source.isTruncated {
                        Text(verbatim: truncationNote(source))
                            .font(.footnote)
                            .foregroundStyle(TMColor.secondaryLabel)
                            .padding(.bottom, 8)
                            .accessibilityIdentifier("original-truncated")
                    }
                    ForEach(Array(Self.chunks(of: source.text).enumerated()), id: \.offset) { _, chunk in
                        Text(verbatim: chunk)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding()
            }
            .accessibilityIdentifier("original-text")
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if case .loaded(let source) = state {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = source.text
                    toasts.show(Toast(message: String(localized: "Copied")))
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .accessibilityIdentifier("original-copy")
                ShareLink(item: OriginalFile(session: session, emailID: emailID), preview: SharePreview(OriginalFile.fileName)) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("original-share")
            }
        }
    }

    private func load() async {
        state = .loading
        do {
            state = .loaded(try await ReaderModel(session: session).loadOriginalSource(emailId: emailID))
        } catch {
            state = .failed(LoadFailure(error))
        }
    }

    private func truncationNote(_ source: OriginalSource) -> String {
        let shown = ByteCountFormatter.string(fromByteCount: Int64(source.text.utf8.count), countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: Int64(source.totalBytes), countStyle: .file)
        return String(localized: "Showing the start of the message (\(shown) of \(total)). Share the message to get all of it.")
    }

    /// The source in blocks of lines, so a long message is laid out as it scrolls into view.
    private static func chunks(of text: String, lines: Int = 40) -> [String] {
        var result: [String] = []
        var current: [Substring] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            current.append(line)
            if current.count == lines {
                result.append(current.joined(separator: "\n"))
                current = []
            }
        }
        if !current.isEmpty { result.append(current.joined(separator: "\n")) }
        return result
    }
}

/// The whole message as an `.eml` file for the share sheet, downloaded when the user picks a target.
private struct OriginalFile: Transferable {
    static let fileName = "message.eml"

    let session: AccountSession
    let emailID: String

    /// The file lives in the attachment cache of the account, so "Delete local data" and sign-out remove it, and under
    /// complete file protection. It is removed again when the view closes, after the share sheet is over.
    static func url(session: AccountSession, emailID: String) -> URL {
        AttachmentCache().url(account: session.id, blob: BlobRef(kind: .message, id: "share-\(emailID)"), name: fileName)
    }

    static func remove(session: AccountSession, emailID: String) {
        try? FileManager.default.removeItem(at: url(session: session, emailID: emailID).deletingLastPathComponent())
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .emailMessage) { item in
            remove(session: item.session, emailID: item.emailID)
            let file = url(session: item.session, emailID: item.emailID)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete])
            try await MainActor.run { ReaderModel(session: item.session) }.saveOriginalSource(emailId: item.emailID, to: file)
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
            return SentTransferredFile(file, allowAccessingOriginalFile: false)
        }
    }
}
