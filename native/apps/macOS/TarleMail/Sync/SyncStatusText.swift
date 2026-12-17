import Foundation
import TMSync

/// What the sidebar footer says about the sync of the active account (plans/01 M7.1).
struct SyncStatusLine: Equatable {
    enum Tone: Equatable {
        case normal, offline, error
    }

    var text: String
    var tone: Tone
    var isSyncing = false
    /// A failed pass can be repeated with the Retry button.
    var canRetry = false

    /// The line for `status`. `isReachable` is false while the Mac has no network path, which wins over the last result
    /// of the engine (a pass that started offline reports `offline` only after its request failed). `pending` counts the
    /// outbox items that still have to reach the server.
    static func make(status: SyncStatus, isReachable: Bool = true, pending: Int = 0, now: Date = Date()) -> SyncStatusLine {
        if !isReachable || status == .offline {
            return SyncStatusLine(text: offlineText(pending: pending), tone: .offline)
        }
        switch status {
        case .idle:
            return SyncStatusLine(text: String(localized: "Waiting to sync"), tone: .normal)
        case .syncing:
            return SyncStatusLine(text: String(localized: "Syncing…"), tone: .normal, isSyncing: true)
        case .upToDate(let date):
            return SyncStatusLine(text: updatedText(since: date, now: now), tone: .normal)
        case .offline:
            return SyncStatusLine(text: offlineText(pending: pending), tone: .offline)
        case .authFailed:
            return SyncStatusLine(text: String(localized: "Sign in again"), tone: .error)
        case .error(.forbidden):
            return SyncStatusLine(text: String(localized: "No access to this mailbox"), tone: .error)
        case .error:
            return SyncStatusLine(text: String(localized: "Sync failed"), tone: .error, canRetry: true)
        }
    }

    static func offlineText(pending: Int) -> String {
        pending > 0 ? String(localized: "Offline – \(pending) actions pending") : String(localized: "Offline")
    }

    /// "Updated just now", "Updated 2 min ago", "Updated 3 h ago", then the date.
    static func updatedText(since date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60:
            return String(localized: "Updated just now")
        case ..<3_600:
            let minutes = Int(seconds / 60)
            return String(localized: "Updated \(minutes) min ago")
        case ..<86_400:
            let hours = Int(seconds / 3_600)
            return String(localized: "Updated \(hours) h ago")
        default:
            return String(localized: "Updated \(date.formatted(date: .abbreviated, time: .shortened))")
        }
    }
}
