import Foundation
import Testing
import TMFeatures
@testable import TarleMail

/// Sheets are presented above the lock screen, so a composer that is opened while the app is locked (a `mailto:` or
/// compose deep link, a shared item) waits for the unlock.
@MainActor
@Suite("Composer and the app lock")
struct LockedPresentationTests {
    private func lockedLock() -> AppLock {
        let defaults = isolatedDefaults()
        defaults.set(true, forKey: "tm.appLock.enabled")
        return AppLock(defaults: defaults)
    }

    @Test func aComposeLinkWhileLockedShowsNoComposerBeforeTheUnlock() async throws {
        let (_, session, _) = try await signedInEnvironment()
        let lock = lockedLock()
        #expect(lock.isLocked)
        let coordinator = ComposeCoordinator(
            toasts: ToastCenter(), vault: ComposeVault(directory: FileManager.default.temporaryDirectory.appending(path: "tm-lock-\(UUID().uuidString)")))
        let link = try #require(URL(string: "tarlemail://compose?to=ada@example.com"))
        guard case .compose(let kind)? = AppLink.parse(link) else {
            Issue.record("not a compose link")
            return
        }
        coordinator.open(kind, in: session)
        // What the sheet binding reads: nothing while locked, the composer once the lock is gone.
        if coordinator.opensInWindow {
            #expect(coordinator.takeWindowRequest(isLocked: lock.isLocked) == nil && coordinator.windowRequest != nil)
            #expect(coordinator.takeWindowRequest(isLocked: false) != nil && coordinator.windowRequest == nil)
        } else {
            #expect(coordinator.presented != nil)
            #expect(coordinator.presentedSession(isLocked: lock.isLocked) == nil)
            #expect(coordinator.presentedSession(isLocked: false) === coordinator.presented)
        }
    }

    /// When the app locks while a composer sheet is open, the binding reads nil and SwiftUI dismisses the sheet and writes
    /// nil back. That write must not throw the composer away: it comes back after the unlock.
    @Test func lockingWhileTheComposerIsOpenKeepsTheComposer() async throws {
        let (_, session, _) = try await signedInEnvironment()
        let coordinator = ComposeCoordinator(
            toasts: ToastCenter(), vault: ComposeVault(directory: FileManager.default.temporaryDirectory.appending(path: "tm-lock-\(UUID().uuidString)")))
        coordinator.open(.new, in: session)
        guard !coordinator.opensInWindow else { return }
        let open = try #require(coordinator.presented)

        coordinator.setPresentedSession(nil, isLocked: true)
        #expect(coordinator.presented === open)
        #expect(coordinator.presentedSession(isLocked: false) === open)

        // Without the lock a dismissal (swipe down, Cancel) closes the sheet as before.
        coordinator.setPresentedSession(nil, isLocked: false)
        #expect(coordinator.presented == nil)
    }
}
