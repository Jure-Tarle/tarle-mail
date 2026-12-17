import Foundation
import TMFeatures
import TMSync
@testable import TarleMail

/// Waits until `condition` holds (polling); false after about ten seconds.
@MainActor
func eventually(_ condition: @MainActor () async throws -> Bool) async -> Bool {
    for _ in 0..<2000 {
        if (try? await condition()) == true { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return (try? await condition()) == true
}

/// A fresh suite of defaults, so a test never sees another test's settings.
func isolatedDefaults() -> UserDefaults {
    let suite = "tm.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite) ?? .standard
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

/// The app's environment on the fake mail server, signed in with the fixture's device key, first sync done.
@MainActor
func signedInEnvironment(mail: FakeMailData = FakeMailData()) async throws -> (environment: AppEnvironment, session: AccountSession, mail: FakeMailData) {
    let environment = AppEnvironment(configuration: UITestFixtures.configuration(mail: mail))
    let session = try await environment.signIn(with: UITestFixtures.deviceCredential)
    let synced = await eventually {
        if case .upToDate = session.syncStatus { true } else { false }
    }
    guard synced else { throw TestFailure.notSynced }
    return (environment, session, mail)
}

enum TestFailure: Error {
    case notSynced
}
