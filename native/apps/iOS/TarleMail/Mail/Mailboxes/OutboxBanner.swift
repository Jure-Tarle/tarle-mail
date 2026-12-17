import SwiftUI
import TMDesign
import TMFeatures
import TMModel
import TMStore

/// Mail that waits to be sent (plans/02 I5.4): shown above the mailbox list while the outbox holds a send, with Retry
/// and Discard for one that failed.
struct OutboxBanner: View {
    let session: AccountSession
    @State private var waiting = 0
    @State private var failed: [OutboxEntry] = []

    var body: some View {
        VStack(spacing: 0) {
            if let entry = failed.first {
                banner(
                    systemImage: "exclamationmark.triangle.fill", tint: TMColor.danger,
                    text: Text("\(failed.count) messages could not be sent."), detail: entry.lastError
                ) {
                    Button("Retry") {
                        Task { for item in failed { try? await session.services.outbox.retry(id: item.id) } }
                    }
                    .accessibilityIdentifier("outbox-retry")
                    Button("Discard", role: .destructive) {
                        Task {
                            for item in failed { try? await session.services.outbox.discard(id: item.id) }
                            session.notifyChanged()
                        }
                    }
                    .accessibilityIdentifier("outbox-discard")
                }
            } else if waiting > 0 {
                banner(systemImage: "paperplane", tint: TMColor.accent, text: Text("\(waiting) messages waiting to send."), detail: nil) {}
            }
        }
        .task {
            await reload()
            for await _ in session.changes() { await reload() }
        }
    }

    private func reload() async {
        guard let entries = try? await session.services.store.outbox(states: nil) else { return }
        let sends = entries.filter { $0.item.kind == .send }
        failed = sends.filter { $0.item.state == .failed }
        waiting = sends.count - failed.count
    }

    private func banner(
        systemImage: String, tint: Color, text: Text, detail: String?, @ViewBuilder actions: () -> some View
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                text.font(TMTypography.banner)
                if let detail {
                    Text(verbatim: detail)
                        .font(TMTypography.secondary)
                        .foregroundStyle(TMColor.secondaryLabel)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            actions()
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("outbox-banner")
    }
}
