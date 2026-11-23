import SwiftUI
import TMDesign
import TMFeatures
import TMStore
import TMSync

/// The sentence under the mailbox list (plans/02 I7.1): when the cache was last brought up to date, or that the device is
/// offline, each with the number of changes still waiting in the outbox.
enum SyncStatusFormatter {
    static func text(for status: SyncStatus, pending: Int, locale: Locale = .current) -> String {
        switch status {
        case .offline:
            return pending > 0 ? String(localized: "Offline – \(pending) pending") : String(localized: "Offline")
        case .authFailed:
            return String(localized: "Sign in again")
        case .idle:
            return withPending(String(localized: "Waiting to sync"), pending)
        case .syncing:
            return withPending(String(localized: "Syncing…"), pending)
        case .upToDate(let date):
            let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
            return withPending(String(localized: "Updated \(time)"), pending)
        case .error:
            return withPending(String(localized: "Sync failed"), pending)
        }
    }

    private static func withPending(_ text: String, _ pending: Int) -> String {
        pending > 0 ? String(localized: "\(text) · \(pending) pending") : text
    }
}

/// How many changes wait for the server. A message that is written offline leaves a draft save (several, while it is
/// typed) and a send in the outbox; they count as one, because the user wrote one message.
enum OutboxCounter {
    static func pending(_ entries: [OutboxEntry]) -> Int {
        var drafts: Set<UUID> = []
        var others = 0
        for entry in entries where entry.item.state != .failed {
            switch entry.item.payload {
            case .saveDraft(let draft), .send(let draft, _): drafts.insert(draft.id)
            case .setKeywords, .move, .delete: others += 1
            }
        }
        return drafts.count + others
    }
}

/// Counts what is waiting in the outbox: changes and messages not yet on the server, not the failed ones (the banner
/// and the outbox screen deal with those).
struct SyncStatusLine: View {
    let session: AccountSession
    @State private var pending = 0

    var body: some View {
        Text(SyncStatusFormatter.text(for: session.syncStatus, pending: pending))
            .font(TMTypography.secondary)
            // Secondary text on the bar material fails the contrast audit.
            .foregroundStyle(TMColor.primaryLabel)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(.bar)
            .accessibilityIdentifier("sync-status")
            .task {
                await reload()
                for await _ in session.changes(of: [.outbox]) { await reload() }
            }
    }

    private func reload() async {
        guard let entries = try? await session.services.store.outbox(states: [.pending, .inFlight]) else { return }
        pending = OutboxCounter.pending(entries)
    }
}
