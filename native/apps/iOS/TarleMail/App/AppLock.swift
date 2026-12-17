import LocalAuthentication
import Observation
import SwiftUI

/// The optional Face ID / Touch ID lock (plans/02 I2.3): on opening the app and after a chosen time in the
/// background. The cover hides the content in the app switcher while the lock is on.
@MainActor
@Observable
final class AppLock {
    enum Timeout: Int, CaseIterable, Identifiable {
        case immediately = 0
        case oneMinute = 60
        case fiveMinutes = 300
        case fifteenMinutes = 900

        var id: Int { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .immediately: "Immediately"
            case .oneMinute: "After 1 minute"
            case .fiveMinutes: "After 5 minutes"
            case .fifteenMinutes: "After 15 minutes"
            }
        }
    }

    private enum Key {
        static let enabled = "tm.appLock.enabled"
        static let timeout = "tm.appLock.timeout"
    }

    private(set) var isEnabled: Bool
    var timeout: Timeout {
        didSet { defaults.set(timeout.rawValue, forKey: Key.timeout) }
    }
    private(set) var isLocked: Bool
    private(set) var isAuthenticating = false
    private(set) var lastFailure: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var backgroundedAt: Date?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let enabled = defaults.bool(forKey: Key.enabled)
        isEnabled = enabled
        isLocked = enabled
        timeout = Timeout(rawValue: defaults.integer(forKey: Key.timeout)) ?? .immediately
    }

    /// Whether the device can authenticate at all (biometry or passcode).
    var isAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    /// Turning the lock on asks once, so a user cannot lock themselves out with a biometry that does not work.
    func setEnabled(_ enabled: Bool) async {
        if enabled {
            guard await authenticate() else { return }
        }
        isEnabled = enabled
        defaults.set(enabled, forKey: Key.enabled)
        isLocked = false
    }

    func unlock() async {
        guard isLocked, !isAuthenticating else { return }
        if await authenticate() { isLocked = false }
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            backgroundedAt = backgroundedAt ?? Date()
        case .active:
            if isEnabled, let backgroundedAt, Date().timeIntervalSince(backgroundedAt) >= Double(timeout.rawValue) {
                isLocked = true
            }
            backgroundedAt = nil
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    private func authenticate() async -> Bool {
        isAuthenticating = true
        defer { isAuthenticating = false }
        lastFailure = nil
        let context = LAContext()
        do {
            return try await context.evaluatePolicy(
                .deviceOwnerAuthentication, localizedReason: String(localized: "Unlock Tarle Mail"))
        } catch {
            lastFailure = error.localizedDescription
            return false
        }
    }
}
