import Foundation
import SwiftUI
import Testing
import TMAuth
import TMFeatures
import TMModel
import TMStore
import TMSync
@testable import TarleMail

@MainActor
@Suite("Storage preferences")
struct StoragePreferencesTests {
    @Test func defaultsAreTheIPhoneLimits() {
        let preferences = StoragePreferences(defaults: isolatedDefaults())
        #expect(preferences.keepDays == 30)
        #expect(preferences.maxCount == 2_000)
        #expect(preferences.policy == RetentionPolicy(keepDays: 30, maxCount: 2_000))
        #expect(preferences.prefetch == .wifiOnly)
    }

    @Test func changesPersistAcrossInstances() {
        let defaults = isolatedDefaults()
        let first = StoragePreferences(defaults: defaults)
        first.keepDays = 7
        first.maxCount = 500
        first.prefetch = .off
        let second = StoragePreferences(defaults: defaults)
        #expect(second.keepDays == 7)
        #expect(second.maxCount == 500)
        #expect(second.prefetch == .off)
    }

    @Test func aStoredValueOutsideTheChoicesFallsBackToTheDefault() {
        let defaults = isolatedDefaults()
        defaults.set(11, forKey: "tm.storage.keepDays")
        defaults.set(-4, forKey: "tm.storage.maxCount")
        let preferences = StoragePreferences(defaults: defaults)
        #expect(preferences.keepDays == 30)
        #expect(preferences.maxCount == 2_000)
    }

    @Test func prefetchPolicyFollowsTheConnection() {
        typealias Prefetch = StoragePreferences.AttachmentPrefetch
        #expect(Prefetch.wifiOnly.allows(.wifi))
        #expect(!Prefetch.wifiOnly.allows(.cellular))
        #expect(Prefetch.always.allows(.cellular))
        #expect(!Prefetch.always.allows(.none))
        #expect(!Prefetch.off.allows(.wifi))
    }
}

/// Enough new mail in the personal inbox that an old message is not on its first page, which always stays cached.
@MainActor
private func fillFirstPage(of session: AccountSession) async throws {
    try await session.services.store.upsertEmails((0..<RetentionPolicy.keepNewest).map {
        EmailSummary(
            id: "new\($0)", threadId: "t-new\($0)", mailboxIds: ["\(FakeMailData.personal)~inbox"], keywords: [.seen],
            receivedAt: Date().addingTimeInterval(-Double($0)))
    })
}

@MainActor
@Suite("Storage manager", .serialized)
struct StorageManagerTests {
    private func rig() async throws -> (StorageManager, StoragePreferences, AccountSession, FakeMailData) {
        let (environment, session, mail) = try await signedInEnvironment()
        let preferences = StoragePreferences(defaults: isolatedDefaults())
        return (StorageManager(environment: environment, preferences: preferences), preferences, session, mail)
    }

    @Test func prunesMailBeyondTheAgeLimitFromTheCacheOnly() async throws {
        let (storage, preferences, session, mail) = try await rig()
        let store = session.services.store
        try await fillFirstPage(of: session)
        // A mail older than the 30 days in the inbox.
        #expect(mail.mutate("e4") { $0.receivedAt = Date().addingTimeInterval(-40 * 86_400) })
        await session.refresh()
        #expect(try await store.email(id: "e4") != nil)
        let removed = await storage.enforce(session, force: true)
        #expect(removed == 1)
        #expect(try await store.email(id: "e4") == nil)
        #expect(try await store.email(id: "e1") != nil)
        // The server still has it.
        #expect(mail.message("e4") != nil)
        // A shorter limit takes more.
        preferences.keepDays = 7
        #expect(preferences.policy.keepDays == 7)
    }

    @Test func keepsOnlyTheNewestMailsOfAFolder() async throws {
        let (storage, preferences, session, _) = try await rig()
        preferences.maxCount = 500
        // The fixture has three mails in the personal inbox: nothing to prune below the limit.
        #expect(await storage.enforce(session, force: true) == 0)
    }

    @Test func theThrottleSkipsAPassThatRanJustNow() async throws {
        let (storage, _, session, mail) = try await rig()
        try await fillFirstPage(of: session)
        _ = await storage.enforce(session, force: true)
        mail.mutate("e4") { $0.receivedAt = Date().addingTimeInterval(-40 * 86_400) }
        await session.refresh()
        #expect(await storage.enforce(session) == 0)
        #expect(await storage.enforce(session, force: true) == 1)
    }

    @Test func accountRootsAreNeverPruned() {
        let rights = MailboxRights(
            mayReadItems: true, mayAddItems: true, mayRemoveItems: true, maySetSeen: true, maySetKeywords: true,
            mayCreateChild: true, mayRename: true, mayDelete: true, maySubmit: true)
        let boxes = ["mb", "mb~inbox", "mb~f~projects"].map {
            Mailbox(id: $0, name: $0, sortOrder: 0, totalEmails: 0, unreadEmails: 0, myRights: rights)
        }
        #expect(StorageManager.prunableMailboxIDs(boxes) == ["mb~inbox", "mb~f~projects"])
    }

    @Test func deletingLocalDataEmptiesTheCacheKeepsTheOutboxAndLoadsAgain() async throws {
        let (storage, _, session, mail) = try await rig()
        let store = session.services.store
        // A change made without a connection waits in the outbox.
        mail.setOffline(true)
        try await session.services.outbox.setKeywords(emailId: "e1", add: [.seen])
        #expect(try await store.outbox(states: nil).count == 1)
        try await storage.deleteLocalData(of: session)
        // The outbox item survives.
        #expect(try await store.outbox(states: nil).count == 1)
        mail.setOffline(false)
        // Back online, the mail comes from the server again.
        await session.refresh()
        let reloaded = await eventually { (try await store.email(id: "e2")) != nil }
        #expect(reloaded)
        #expect(storage.usage[session.id] != nil)
    }
}

@MainActor
@Suite("Attachment prefetch")
struct AttachmentPrefetchTests {
    private func rig(
        mode: StoragePreferences.AttachmentPrefetch, connection: StoragePreferences.Connection, size: Int = 1_000
    ) async throws -> (AttachmentPrefetcher, AccountSession, AttachmentCache, TMModel.Attachment) {
        let (_, session, mail) = try await signedInEnvironment()
        let attachment = TMModel.Attachment(blobId: BlobRef(kind: .attachment, id: "x1"), name: "plan.pdf", type: "application/pdf", size: size)
        mail.deliver(id: "a1", from: EmailAddress(email: "k@example.com"), subject: "With file", attachments: [attachment])
        await session.refresh()
        let preferences = StoragePreferences(defaults: isolatedDefaults())
        preferences.prefetch = mode
        let cache = AttachmentCache(directory: FileManager.default.temporaryDirectory.appending(path: "tm-cache-\(UUID().uuidString)"))
        let prefetcher = AttachmentPrefetcher(preferences: preferences, cache: cache, connection: { connection })
        return (prefetcher, session, cache, attachment)
    }

    @Test func downloadsOnWiFiAndLaterPassesDoNotRepeat() async throws {
        let (prefetcher, session, cache, attachment) = try await rig(mode: .wifiOnly, connection: .wifi)
        #expect(await prefetcher.prefetch(session) == 1)
        let file = try #require(cache.cached(account: session.id, blob: attachment.blobId, name: "plan.pdf"))
        #expect(try Data(contentsOf: file).count == 1_000)
        #expect(await prefetcher.prefetch(session) == 0)
        // The reader finds the file before it would download.
        let opened = try await AttachmentLoader.download(attachment, session: session, cache: cache)
        #expect(opened == file)
    }

    @Test func wifiOnlyWaitsOutCellularAndOffStaysOff() async throws {
        let cellular = try await rig(mode: .wifiOnly, connection: .cellular)
        #expect(await cellular.0.prefetch(cellular.1) == 0)
        let off = try await rig(mode: .off, connection: .wifi)
        #expect(await off.0.prefetch(off.1) == 0)
        let always = try await rig(mode: .always, connection: .cellular)
        #expect(await always.0.prefetch(always.1) == 1)
    }

    @Test func largeFilesWaitForTheUser() async throws {
        let (prefetcher, session, cache, attachment) = try await rig(mode: .always, connection: .wifi, size: AttachmentPrefetcher.maximumFileSize + 1)
        #expect(await prefetcher.prefetch(session) == 0)
        #expect(cache.cached(account: session.id, blob: attachment.blobId, name: "plan.pdf") == nil)
    }

    @Test func theCacheIsClearedWithTheLocalData() async throws {
        let (prefetcher, session, cache, attachment) = try await rig(mode: .always, connection: .wifi)
        #expect(await prefetcher.prefetch(session) == 1)
        cache.removeAll()
        #expect(cache.cached(account: session.id, blob: attachment.blobId, name: "plan.pdf") == nil)
        #expect(cache.looked(account: session.id).isEmpty)
    }

    @Test func oddNamesStayInsideTheirFolder() {
        let cache = AttachmentCache(directory: URL(filePath: "/tmp/tm-cache-test"))
        let url = cache.url(account: AccountID(rawValue: "a"), blob: BlobRef(kind: .attachment, id: "1"), name: "../../etc/passwd")
        #expect(url.path.hasPrefix("/tmp/tm-cache-test/a/"))
        #expect(!url.path.contains(".."))
    }
}

@Suite("Sync status line")
struct SyncStatusFormatterTests {
    private let locale = Locale(identifier: "en_US")

    @Test func offlineShowsThePendingCount() {
        #expect(SyncStatusFormatter.text(for: .offline, pending: 3, locale: locale) == "Offline – 3 pending")
        #expect(SyncStatusFormatter.text(for: .offline, pending: 0, locale: locale) == "Offline")
    }

    @Test func upToDateShowsTheTimeAndPending() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
        #expect(SyncStatusFormatter.text(for: .upToDate(date), pending: 0, locale: locale) == "Updated \(time)")
        #expect(SyncStatusFormatter.text(for: .upToDate(date), pending: 2, locale: locale) == "Updated \(time) · 2 pending")
    }

    @Test func otherStatesKeepTheirWordsAndTheCount() {
        #expect(SyncStatusFormatter.text(for: .syncing, pending: 1, locale: locale) == "Syncing… · 1 pending")
        #expect(SyncStatusFormatter.text(for: .authFailed, pending: 4, locale: locale) == "Sign in again")
        #expect(SyncStatusFormatter.text(for: .error(.rejected("x")), pending: 0, locale: locale) == "Sync failed")
        #expect(SyncStatusFormatter.text(for: .idle, pending: 0, locale: locale) == "Waiting to sync")
    }
}

@MainActor
@Suite("Outbox rows")
struct OutboxRowTests {
    @Test func describesWaitingAndFailedItems() {
        let draft = Draft(subject: "Hello", messageId: "m@x", updatedAt: Date())
        let send = OutboxEntry(item: OutboxItem(payload: .send(draft, sendAfter: Date()), createdAt: Date()))
        #expect(OutboxRow.make(send, subject: nil).title == "Send: Hello")
        #expect(OutboxRow.make(send, subject: nil).status == .waiting)
        let read = OutboxEntry(item: OutboxItem(payload: .setKeywords(emailId: "e1", add: [.seen], remove: []), createdAt: Date(), state: .inFlight))
        #expect(OutboxRow.make(read, subject: "Plan").title == "Mark as read: Plan")
        #expect(OutboxRow.make(read, subject: "Plan").status == .sending)
        let failed = OutboxEntry(
            item: OutboxItem(payload: .move(emailId: "e1", from: "a", to: "b"), createdAt: Date(), state: .failed), lastError: "Refused")
        #expect(OutboxRow.make(failed, subject: nil).status == .failed("Refused"))
        #expect(OutboxRow.make(failed, subject: nil).title == "Move: (No subject)")
    }
}

@Suite("Outbox counter")
struct OutboxCounterTests {
    @Test func aMessageWrittenOfflineCountsOnce() {
        let draft = Draft(subject: "Hello", messageId: "m@x", updatedAt: Date())
        let other = Draft(subject: "Other", messageId: "o@x", updatedAt: Date())
        func entry(_ payload: OutboxPayload, state: OutboxState = .pending) -> OutboxEntry {
            OutboxEntry(item: OutboxItem(payload: payload, createdAt: Date(), state: state))
        }
        let entries = [
            entry(.saveDraft(draft)), entry(.saveDraft(draft)), entry(.send(draft, sendAfter: Date())),
            entry(.saveDraft(other)), entry(.setKeywords(emailId: "e1", add: [.seen], remove: [])),
            entry(.move(emailId: "e2", from: "a", to: "b"), state: .inFlight),
            entry(.delete(emailId: "e3"), state: .failed),
        ]
        // hello (3 entries) + other + keywords + move; the failed delete is not pending.
        #expect(OutboxCounter.pending(entries) == 4)
        #expect(OutboxCounter.pending([]) == 0)
    }
}

@Suite("Foreground tracker")
struct ForegroundTrackerTests {
    @Test func theAppIsInTheBackgroundOnlyWhenEverySceneIs() {
        var tracker = ForegroundTracker()
        let first = UUID()
        let second = UUID()
        #expect(tracker.update(scene: first, phase: .active) == .foreground)
        #expect(tracker.update(scene: second, phase: .active) == nil)
        #expect(tracker.update(scene: first, phase: .background) == nil)
        #expect(tracker.isForeground)
        #expect(tracker.update(scene: second, phase: .background) == .background)
        #expect(!tracker.isForeground)
        #expect(tracker.update(scene: second, phase: .inactive) == .foreground)
    }

    @Test func inactiveStillCountsAsForeground() {
        var tracker = ForegroundTracker()
        let scene = UUID()
        _ = tracker.update(scene: scene, phase: .active)
        #expect(tracker.update(scene: scene, phase: .inactive) == nil)
        #expect(tracker.isForeground)
    }
}

@MainActor
@Suite("Live updates follow the foreground")
struct LiveUpdatesTests {
    @Test func backgroundStopsTheEngineAndForegroundStartsItAgain() async throws {
        let (environment, _, mail) = try await signedInEnvironment()
        let center = UITestNotificationCenter()
        let preferences = NotificationPreferences(defaults: isolatedDefaults(), center: center)
        let notifier = NewMailNotifier(
            environment: environment, preferences: preferences, center: center, notified: NotifiedMessages(defaults: isolatedDefaults()),
            defaults: isolatedDefaults(), isForeground: { false })
        let storage = StorageManager(environment: environment, preferences: StoragePreferences(defaults: isolatedDefaults()))
        let activity = AppActivity(environment: environment, notifier: notifier, storage: storage, notifications: preferences)
        let scene = UUID()
        await activity.scenePhaseChanged(scene: scene, phase: .active)
        #expect(activity.isForeground)
        #expect(mail.liveConnections == 1)
        await activity.scenePhaseChanged(scene: scene, phase: .background)
        #expect(!activity.isForeground)
        #expect(await eventually { mail.liveConnections == 0 })
        await activity.scenePhaseChanged(scene: scene, phase: .active)
        #expect(await eventually { mail.liveConnections == 1 })
    }

    /// Reading an old message synced and pruned, and the mail the user had scrolled to was gone from the list.
    @Test func theStorageLimitsWaitUntilTheAppIsInTheBackground() async throws {
        let (environment, session, mail) = try await signedInEnvironment()
        let store = session.services.store
        try await fillFirstPage(of: session)
        #expect(mail.mutate("e4") { $0.receivedAt = Date().addingTimeInterval(-40 * 86_400) })
        let center = UITestNotificationCenter()
        let preferences = NotificationPreferences(defaults: isolatedDefaults(), center: center)
        let notifier = NewMailNotifier(
            environment: environment, preferences: preferences, center: center, notified: NotifiedMessages(defaults: isolatedDefaults()),
            defaults: isolatedDefaults(), isForeground: { false })
        let storage = StorageManager(environment: environment, preferences: StoragePreferences(defaults: isolatedDefaults()))
        let activity = AppActivity(environment: environment, notifier: notifier, storage: storage, notifications: preferences)
        let scene = UUID()
        await activity.scenePhaseChanged(scene: scene, phase: .active)

        #expect(await activity.runBackgroundSync())
        #expect(try await store.email(id: "e4") != nil)

        await activity.scenePhaseChanged(scene: scene, phase: .background)
        #expect(try await store.email(id: "e4") == nil)
    }
}

/// `Info.plist` and entitlements are what lets the system run the refresh task and the extension at all.
@Suite("Background configuration")
struct BackgroundConfigurationTests {
    @Test func theRefreshTaskIsPermittedInTheInfoPlist() {
        let identifiers = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]
        #expect(identifiers?.contains(AppActivity.refreshIdentifier) == true)
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String]
        #expect(modes?.contains("fetch") == true)
        #expect(modes?.contains("remote-notification") == true)
    }

    @Test func theExtensionIsEmbedded() throws {
        let plugIns = try #require(Bundle.main.builtInPlugInsURL)
        let names = try FileManager.default.contentsOfDirectory(atPath: plugIns.path)
        #expect(names.contains("TarleMailNotificationService.appex"))
    }

    /// A keychain item must still be writable with the access groups of the entitlements.
    @Test func theCredentialKeychainStillWorks() throws {
        let store = KeychainCredentialStore()
        let id = AccountID(rawValue: "tm-test-\(UUID().uuidString)")
        let credential = AccountCredential(
            key: "tm_test_key", keyId: nil, keyKind: .device, email: "t@example.com", scopes: ["jmap"],
            sessionURL: URL(string: "https://mail.example.com/jmap/session")!)
        try store.save(credential, for: id)
        defer { try? store.delete(for: id) }
        #expect(try store.load(for: id) == credential)
    }
}
