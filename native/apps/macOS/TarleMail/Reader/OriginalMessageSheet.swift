import AppKit
import SwiftUI
import TMDesign
import TMFeatures

/// Message > View Original: the raw RFC 5322 source of the message as plain monospaced text, with Copy and Save. The
/// source is text only; nothing in it is rendered or loaded.
struct OriginalMessageSheet: View {
    let model: MailWindowModel
    let original: OriginalMessage

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Original Message")
                    .font(TMTypography.sectionTitle)
                Spacer()
                Button("Copy", systemImage: "doc.on.doc") { copy() }
                    .disabled(source == nil)
                    .accessibilityIdentifier("original.copy")
                Button("Save…", systemImage: "square.and.arrow.down") { save() }
                    .disabled(source == nil)
                    .accessibilityIdentifier("original.save")
                Button("Done") { model.closeOriginal() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("original.done")
            }
            .padding(12)
            Divider()
            content
        }
        .frame(minWidth: 640, idealWidth: 760, minHeight: 440, idealHeight: 560)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("original.sheet")
    }

    private var source: OriginalSource? {
        if case .loaded(let source) = original.state { source } else { nil }
    }

    @ViewBuilder
    private var content: some View {
        switch original.state {
        case .loading:
            LoadingStateView("Loading the source…")
        case .failed(let failure):
            ErrorStateView(message: failure.message) { model.showOriginal() }
        case .loaded(let source):
            VStack(spacing: 0) {
                if source.isTruncated { truncationNote(source) }
                SourceTextView(text: source.text)
                    .accessibilityLabel("Message source")
                    .accessibilityIdentifier("original.text")
            }
        }
    }

    private func truncationNote(_ source: OriginalSource) -> some View {
        let shown = ByteCountFormatter.string(fromByteCount: Int64(source.text.utf8.count), countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: Int64(source.totalBytes), countStyle: .file)
        return Label {
            Text(verbatim: String(localized: "Showing the start of the message (\(shown) of \(total)). Save the message to get all of it."))
        } icon: {
            Image(systemName: "scissors")
        }
        .font(TMTypography.banner)
        .foregroundStyle(TMColor.secondaryLabel)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(TMColor.secondaryBackground)
        .accessibilityIdentifier("original.truncated")
    }

    private func copy() {
        guard let source else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(source.text, forType: .string)
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "message.eml"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        Task { await model.saveOriginal(to: destination) }
    }
}

/// Plain text in a scrolling, selectable text view. `NSTextView` takes a megabyte of source without the cost of one
/// huge SwiftUI `Text`, and it never interprets the text as markup.
private struct SourceTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.usesFindBar = true
        view.textContainerInset = NSSize(width: 8, height: 8)
        view.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        view.textColor = .labelColor
        view.drawsBackground = false
        view.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        view.string = text
    }
}
