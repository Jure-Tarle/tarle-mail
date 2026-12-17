import Foundation
import Testing
import TMSync
@testable import TarleMail

/// The sidebar footer line and the retry schedule of the sync (plans/01 M7.1, M7.2).
@Suite("Sync status")
struct SyncStatusTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func line(_ status: SyncStatus, reachable: Bool = true, pending: Int = 0) -> SyncStatusLine {
        SyncStatusLine.make(status: status, isReachable: reachable, pending: pending, now: now)
    }

    @Test func upToDateSaysHowLongAgo() {
        #expect(line(.upToDate(now.addingTimeInterval(-10))).text == String(localized: "Updated just now"))
        let minutes = 2
        let hours = 3
        #expect(line(.upToDate(now.addingTimeInterval(-125))).text == String(localized: "Updated \(minutes) min ago"))
        #expect(line(.upToDate(now.addingTimeInterval(-3 * 3_600 - 5))).text == String(localized: "Updated \(hours) h ago"))
        #expect(line(.upToDate(now.addingTimeInterval(-125))).tone == .normal)
    }

    @Test func aClockThatWentBackwardsIsJustNow() {
        #expect(line(.upToDate(now.addingTimeInterval(30))).text == String(localized: "Updated just now"))
    }

    @Test func offlineCountsTheActionsThatWait() {
        let none = line(.offline)
        #expect(none.text == String(localized: "Offline"))
        #expect(none.tone == .offline)
        let three = line(.offline, pending: 3)
        let count = 3
        #expect(three.text == String(localized: "Offline – \(count) actions pending"))
        #expect(three.text.contains("3"))
        let one = 1
        #expect(line(.offline, pending: 1).text == String(localized: "Offline – \(one) actions pending"))
    }

    @Test func noNetworkPathWinsOverTheLastResult() {
        let two = 2
        #expect(line(.upToDate(now), reachable: false, pending: 2).text == String(localized: "Offline – \(two) actions pending"))
        #expect(line(.syncing, reachable: false).tone == .offline)
        #expect(line(.error(.transient("503", retryAfter: nil)), reachable: false).canRetry == false)
    }

    @Test func aFailedPassOffersRetry() {
        let failed = line(.error(.transient("503", retryAfter: nil)))
        #expect(failed.text == String(localized: "Sync failed"))
        #expect(failed.tone == .error)
        #expect(failed.canRetry)
        #expect(line(.error(.rejected("no"))).canRetry)
    }

    @Test func aRefusedKeyAsksToSignInAndDoesNotOfferRetry() {
        let authFailed = line(.authFailed)
        #expect(authFailed.text == String(localized: "Sign in again"))
        #expect(authFailed.tone == .error)
        #expect(!authFailed.canRetry)
        #expect(!line(.error(.forbidden)).canRetry)
    }

    @Test func idleAndSyncingHaveTheirOwnText() {
        #expect(line(.idle).text == String(localized: "Waiting to sync"))
        let syncing = line(.syncing)
        #expect(syncing.text == String(localized: "Syncing…"))
        #expect(syncing.isSyncing)
    }

    // MARK: Backoff

    @Test func theSyncRetriesWaitTwoSecondsDoubledUpToFiveMinutes() {
        let backoff = SyncConfiguration().backoff
        let seconds = (1...10).map { backoff.delay(attempt: $0) }
        #expect(seconds == [2, 4, 8, 16, 32, 64, 128, 256, 300, 300].map { Duration.seconds($0) })
        #expect(backoff.delay(attempt: 1_000) == .seconds(300))
    }

    @Test func theOutboxRetriesUseTheSameSchedule() {
        #expect(OutboxConfiguration().backoff == SyncConfiguration().backoff)
    }
}
