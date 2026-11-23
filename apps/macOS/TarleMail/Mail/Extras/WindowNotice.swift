import SwiftUI
import TMDesign

/// What a Tarle Mail extra just did, shown at the bottom of the main window: "Snoozed until …" with Undo, or why it failed.
struct WindowNotice: Identifiable {
    let id = UUID()
    var message: String
    var isError = false
    var undo: (@MainActor () -> Void)?

    static func failure(_ message: String) -> WindowNotice {
        WindowNotice(message: message, isError: true)
    }
}

struct WindowNoticeBanner: View {
    let model: MailWindowModel

    var body: some View {
        if let notice = model.notice {
            HStack(spacing: 10) {
                Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(notice.isError ? TMColor.warning : Color.green)
                    .accessibilityHidden(true)
                Text(verbatim: notice.message)
                    .font(.callout)
                if let undo = notice.undo {
                    Button("Undo") {
                        model.dismissNotice()
                        undo()
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("notice.undo")
                }
                Button("Dismiss", systemImage: "xmark") { model.dismissNotice() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(TMColor.separator))
            .padding(10)
            .transition(.opacity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("notice")
        }
    }
}
