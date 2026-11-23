import SwiftUI
import TMDesign
import TMFeatures

/// The status line of the sidebar footer (plans/01 M7.1): "Updated 2 min ago", "Offline – 3 actions pending", or what
/// failed with a Retry button. The age is redrawn every thirty seconds.
struct SyncStatusView: View {
    @Environment(AppModel.self) private var app
    let session: AccountSession?
    let outbox: OutboxModel?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let line = SyncStatusLine.make(
                status: session?.syncStatus ?? .idle, isReachable: app.background?.liveUpdates.isReachable ?? true,
                pending: outbox?.waiting.count ?? 0, now: context.date)
            HStack(spacing: 6) {
                if line.isSyncing {
                    ProgressView().controlSize(.small)
                } else if line.tone != .normal {
                    Image(systemName: line.tone == .offline ? "wifi.slash" : "exclamationmark.triangle.fill")
                        .imageScale(.small)
                        .foregroundStyle(line.tone == .offline ? Color.secondary : TMColor.warning)
                        .accessibilityHidden(true)
                }
                Text(verbatim: line.text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("sidebar.syncStatus")
                if line.canRetry, let session {
                    Button("Retry") { Task { await session.refresh() } }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .accessibilityIdentifier("sidebar.syncRetry")
                }
            }
        }
    }
}
